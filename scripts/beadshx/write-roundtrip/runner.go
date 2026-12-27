package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"
)

// Mode selects which verification passes the harness executes.
type Mode string

const (
	ModeDifferential   Mode = "differential"
	ModeRoundTrip      Mode = "roundtrip"
	ModeFaultInjection Mode = "fault-injection"
	ModeQualification  Mode = "qualification"
)

// Config holds the runtime parameters for one write-roundtrip harness run.
type Config struct {
	OracleBin       string
	CandidateBin    string
	LogicalStateBin string
	GuardScript     string
	WorkRoot        string
	Scenarios       []Scenario
	FaultProbes     []FaultProbe
	Drills          []QualificationDrill
	Modes           []Mode
	ExpectFail      bool
	KeepWork        bool
	ReportPath      string
}

// CaseResult records the structured outcome of one differential, round-trip,
// fault-injection, or qualification verification case.
type CaseResult struct {
	Mode          Mode              `json:"mode"`
	Scenario      string            `json:"scenario"`
	Category      string            `json:"category,omitempty"`
	MilestoneTask string            `json:"milestoneTask,omitempty"`
	BinaryRoles   map[string]string `json:"binaryRoles,omitempty"`
	OracleExit    *int              `json:"oracleExitCode,omitempty"`
	CandidateExit *int              `json:"candidateExitCode,omitempty"`
	Passed        bool              `json:"passed"`
	ExpectedFail  bool              `json:"expectedFail,omitempty"`
	FailureReason string            `json:"failureReason,omitempty"`
	Detail        string            `json:"detail,omitempty"`
}

// Summary is the machine-readable report emitted by the harness.
type Summary struct {
	SchemaVersion int          `json:"schemaVersion"`
	Verdict       string       `json:"verdict"`
	ExpectFail    bool         `json:"expectFail"`
	Total         int          `json:"total"`
	Passed        int          `json:"passed"`
	Failed        int          `json:"failed"`
	Cases         []CaseResult `json:"cases"`
}

// ValidateSummarySchema validates the structural integrity of a Summary report
// and rejects malformed counts, inconsistent verdicts, or unexplained mismatch
// metadata on passing cases.
func ValidateSummarySchema(s Summary) error {
	if s.SchemaVersion != 1 {
		return fmt.Errorf("unsupported report schemaVersion %d (want 1)", s.SchemaVersion)
	}
	if s.Total != len(s.Cases) {
		return fmt.Errorf("report total=%d does not match len(cases)=%d", s.Total, len(s.Cases))
	}
	if s.Passed+s.Failed != s.Total {
		return fmt.Errorf("report passed(%d)+failed(%d) != total(%d)", s.Passed, s.Failed, s.Total)
	}
	var actualPassed, actualFailed int
	for i, c := range s.Cases {
		if c.Mode == "" || c.Scenario == "" {
			return fmt.Errorf("case[%d] missing mode or scenario", i)
		}
		if c.Passed {
			actualPassed++
			if !c.ExpectedFail && strings.TrimSpace(c.FailureReason) != "" {
				return fmt.Errorf("case[%d] (%s/%s) marked passed with unexplained failureReason: %s", i, c.Mode, c.Scenario, c.FailureReason)
			}
		} else {
			actualFailed++
			if strings.TrimSpace(c.FailureReason) == "" {
				return fmt.Errorf("case[%d] (%s/%s) failed without failureReason", i, c.Mode, c.Scenario)
			}
		}
	}
	if actualPassed != s.Passed || actualFailed != s.Failed {
		return fmt.Errorf("report counts mismatch cases: reported (%d passed, %d failed) vs actual (%d passed, %d failed)",
			s.Passed, s.Failed, actualPassed, actualFailed)
	}
	wantVerdict := "FAIL"
	if s.Total > 0 && s.Failed == 0 {
		wantVerdict = "PASS"
	}
	if s.Verdict != wantVerdict {
		return fmt.Errorf("report verdict %q inconsistent with total=%d failed=%d (want %q)", s.Verdict, s.Total, s.Failed, wantVerdict)
	}
	return nil
}

// EnforcePassingSummary verifies schema integrity and fails closed if any case
// failed, zero cases ran, expect-fail mode was active, or verdict != "PASS".
func EnforcePassingSummary(s Summary) error {
	if err := ValidateSummarySchema(s); err != nil {
		return err
	}
	if s.ExpectFail {
		return errors.New("qualification summary cannot pass under --expect-fail mode")
	}
	if s.Total == 0 {
		return errors.New("report executed 0 cases")
	}
	if s.Failed > 0 || s.Verdict != "PASS" {
		return fmt.Errorf("report verdict is %s (%d/%d failed)", s.Verdict, s.Failed, s.Total)
	}
	return nil
}

type execResult struct {
	ExitCode int
	Stdout   string
	Stderr   string
}

type harness struct {
	cfg                Config
	workRoot           string
	homeDir            string
	configDir          string
	tmpDir             string
	seedDir            string
	baseStatePath      string
	emptySeedDir       string
	emptyBaseStatePath string
	emptySeedReady     bool
	stdout             io.Writer
}

func runHarness(ctx context.Context, cfg Config, stdout io.Writer) (Summary, error) {
	summary := Summary{
		SchemaVersion: 1,
		Verdict:       "FAIL",
		ExpectFail:    cfg.ExpectFail,
	}

	for _, binary := range []struct{ label, path string }{
		{"oracle", cfg.OracleBin},
		{"candidate", cfg.CandidateBin},
		{"logical-state", cfg.LogicalStateBin},
		{"disposable-guard", cfg.GuardScript},
	} {
		info, err := os.Stat(binary.path)
		if err != nil {
			return summary, fmt.Errorf("%s binary/script not accessible (%s): %w", binary.label, binary.path, err)
		}
		if info.IsDir() {
			return summary, fmt.Errorf("%s path is a directory: %s", binary.label, binary.path)
		}
	}

	workRoot := cfg.WorkRoot
	createdTemp := false
	if workRoot == "" {
		var err error
		workRoot, err = os.MkdirTemp("", "beadshx-write-roundtrip-")
		if err != nil {
			return summary, fmt.Errorf("create disposable work root: %w", err)
		}
		createdTemp = true
	} else {
		if err := os.MkdirAll(workRoot, 0o750); err != nil {
			return summary, fmt.Errorf("create work root %s: %w", workRoot, err)
		}
	}
	if createdTemp && !cfg.KeepWork {
		defer func() {
			_ = os.RemoveAll(workRoot)
		}()
	}

	h := &harness{
		cfg:                cfg,
		workRoot:           workRoot,
		homeDir:            filepath.Join(workRoot, "home"),
		configDir:          filepath.Join(workRoot, "config"),
		tmpDir:             filepath.Join(workRoot, "tmp"),
		seedDir:            filepath.Join(workRoot, "seed"),
		baseStatePath:      filepath.Join(workRoot, "base.state.json"),
		emptySeedDir:       filepath.Join(workRoot, "empty-seed"),
		emptyBaseStatePath: filepath.Join(workRoot, "empty-base.state.json"),
		stdout:             stdout,
	}
	for _, dir := range []string{h.homeDir, h.configDir, h.tmpDir, h.seedDir} {
		if err := os.MkdirAll(dir, 0o750); err != nil {
			return summary, fmt.Errorf("create %s: %w", dir, err)
		}
	}
	if err := h.markAndGuardDisposable(h.seedDir); err != nil {
		return summary, err
	}
	if err := h.prepareSeed(ctx); err != nil {
		return summary, fmt.Errorf("prepare seed workspace: %w", err)
	}

	modes := cfg.Modes
	if len(modes) == 0 {
		modes = []Mode{ModeDifferential, ModeRoundTrip, ModeFaultInjection, ModeQualification}
	}

	for _, mode := range modes {
		switch mode {
		case ModeDifferential:
			for _, sc := range cfg.Scenarios {
				res := h.runDifferentialScenario(ctx, sc)
				summary.Cases = append(summary.Cases, res)
			}
		case ModeRoundTrip:
			for _, sc := range cfg.Scenarios {
				res := h.runRoundTripScenario(ctx, sc)
				summary.Cases = append(summary.Cases, res)
			}
		case ModeFaultInjection:
			probes := cfg.FaultProbes
			if len(probes) == 0 {
				probes = DefaultFaultProbes()
			}
			for _, probe := range probes {
				res := h.runFaultProbe(ctx, probe)
				summary.Cases = append(summary.Cases, res)
			}
		case ModeQualification:
			for _, drill := range cfg.Drills {
				res := h.runQualificationDrill(ctx, drill)
				summary.Cases = append(summary.Cases, res)
			}
		default:
			return summary, fmt.Errorf("unknown mode %q", mode)
		}
	}

	for i := range summary.Cases {
		c := &summary.Cases[i]
		c.FailureReason = h.redactText(c.FailureReason)
		c.Detail = h.redactText(c.Detail)
		summary.Total++
		if c.Passed {
			summary.Passed++
		} else {
			summary.Failed++
		}
	}
	if summary.Total > 0 && summary.Failed == 0 {
		summary.Verdict = "PASS"
	} else {
		summary.Verdict = "FAIL"
	}

	if cfg.ReportPath != "" {
		if err := writeJSONFile(cfg.ReportPath, summary); err != nil {
			return summary, fmt.Errorf("write report %s: %w", cfg.ReportPath, err)
		}
	}
	if err := ValidateSummarySchema(summary); err != nil {
		return summary, fmt.Errorf("invalid report summary: %w", err)
	}
	if summary.Total == 0 {
		return summary, errors.New("write-roundtrip executed 0 checks")
	}
	if summary.Failed > 0 {
		return summary, fmt.Errorf("%d of %d write-roundtrip checks failed", summary.Failed, summary.Total)
	}
	return summary, nil
}

func (h *harness) redactText(s string) string {
	if s == "" {
		return s
	}
	replacements := []struct{ old, repl string }{
		{h.workRoot, "<work-root>"},
		{h.cfg.OracleBin, "<oracle>"},
		{h.cfg.CandidateBin, "<candidate>"},
		{h.cfg.LogicalStateBin, "<logical-state>"},
		{h.cfg.GuardScript, "<guard>"},
	}
	out := s
	for _, r := range replacements {
		if r.old != "" {
			out = strings.ReplaceAll(out, r.old, r.repl)
		}
	}
	return out
}

func (h *harness) markAndGuardDisposable(dir string) error {
	marker := filepath.Join(dir, ".beadshx-disposable-fixture")
	if err := os.WriteFile(marker, []byte("disposable\n"), 0o600); err != nil {
		return fmt.Errorf("write disposable marker in %s: %w", dir, err)
	}
	cmd := exec.Command(h.cfg.GuardScript, dir)
	cmd.Env = h.cleanEnv()
	out, err := cmd.CombinedOutput()
	if err != nil {
		return fmt.Errorf("disposable workspace guard rejected %s: %w\n%s", dir, err, strings.TrimSpace(string(out)))
	}
	return nil
}

func (h *harness) cleanEnv() []string {
	pathVal := os.Getenv("PATH")
	return []string{
		"PATH=" + pathVal,
		"HOME=" + h.homeDir,
		"XDG_CONFIG_HOME=" + h.configDir,
		"TMPDIR=" + h.tmpDir,
		"TZ=UTC",
		"BEADS_ACTOR=fixture",
		"BEADS_TELEMETRY_DISABLED=1",
		"BEADS_NO_AUTO_FLUSH=1",
		"BD_DISABLE_METRICS=1",
		"BD_DISABLE_EVENT_FLUSH=1",
		"NO_COLOR=1",
	}
}

func (h *harness) runCLI(ctx context.Context, binary, dir string, args []string) execResult {
	return h.runCLIWithStdin(ctx, binary, dir, args, nil)
}

func (h *harness) runCLIWithStdin(ctx context.Context, binary, dir string, args []string, stdin []byte) execResult {
	cmd := exec.CommandContext(ctx, binary, args...)
	cmd.Dir = dir
	cmd.Env = h.cleanEnv()
	if stdin != nil {
		cmd.Stdin = bytes.NewReader(stdin)
	}
	var stdoutBuf, stderrBuf bytes.Buffer
	cmd.Stdout = &stdoutBuf
	cmd.Stderr = &stderrBuf
	err := cmd.Run()
	exitCode := 0
	if err != nil {
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) {
			exitCode = exitErr.ExitCode()
		} else {
			exitCode = -1
			stderrBuf.WriteString("\nexec error: " + err.Error())
		}
	}
	return execResult{
		ExitCode: exitCode,
		Stdout:   stdoutBuf.String(),
		Stderr:   stderrBuf.String(),
	}
}

func (h *harness) initGitDir(ctx context.Context, dir string) error {
	gitInitSteps := [][]string{
		{"init", "-q"},
		{"config", "user.name", "fixture"},
		{"config", "user.email", "fixture@example.invalid"},
		{"config", "beads.role", "maintainer"},
	}
	for _, args := range gitInitSteps {
		cmd := exec.CommandContext(ctx, "git", args...)
		cmd.Dir = dir
		cmd.Env = h.cleanEnv()
		if out, err := cmd.CombinedOutput(); err != nil {
			return fmt.Errorf("git %v: %w\n%s", args, err, string(out))
		}
	}
	return nil
}

func (h *harness) prepareSeed(ctx context.Context) error {
	if err := h.initGitDir(ctx, h.seedDir); err != nil {
		return err
	}

	seedSteps := [][]string{
		{"init", "--prefix", "test", "--non-interactive", "--skip-agents", "--skip-hooks", "--quiet"},
		{"create", "First issue", "--id", "test-aaa", "--priority", "1", "--description", "Body", "--json"},
		{"create", "Second issue", "--id", "test-bbb", "--priority", "2", "--json"},
		{"create", "Seed wisp", "--id", "test-wisp-1", "--ephemeral", "--priority", "2", "--json"},
		{"comments", "add", "test-aaa", "A comment", "--json"},
		{"label", "add", "test-aaa", "smoke", "--json"},
		{"dep", "add", "test-bbb", "test-aaa"},
		{"config", "set", "types.custom", "gate"},
	}
	for _, args := range seedSteps {
		res := h.runCLI(ctx, h.cfg.OracleBin, h.seedDir, args)
		if res.ExitCode != 0 {
			return fmt.Errorf("seed oracle %v failed (exit %d):\nstdout:\n%s\nstderr:\n%s", args, res.ExitCode, res.Stdout, res.Stderr)
		}
	}
	if err := h.exportLogicalState(ctx, h.seedDir, h.baseStatePath); err != nil {
		return fmt.Errorf("export seed logical state: %w", err)
	}
	return nil
}

func (h *harness) ensureEmptySeed(ctx context.Context) error {
	if h.emptySeedReady {
		return nil
	}
	if err := os.MkdirAll(h.emptySeedDir, 0o750); err != nil {
		return fmt.Errorf("create empty seed dir: %w", err)
	}
	if err := h.markAndGuardDisposable(h.emptySeedDir); err != nil {
		return err
	}
	if err := h.initGitDir(ctx, h.emptySeedDir); err != nil {
		return err
	}
	res := h.runCLI(ctx, h.cfg.OracleBin, h.emptySeedDir, []string{
		"init", "--prefix", "test", "--non-interactive", "--skip-agents", "--skip-hooks", "--quiet",
	})
	if res.ExitCode != 0 {
		return fmt.Errorf("empty seed init failed (exit %d): %s", res.ExitCode, strings.TrimSpace(res.Stderr))
	}
	if err := h.exportLogicalState(ctx, h.emptySeedDir, h.emptyBaseStatePath); err != nil {
		return fmt.Errorf("export empty seed logical state: %w", err)
	}
	h.emptySeedReady = true
	return nil
}

func (h *harness) cloneFrom(srcDir, name string) (string, error) {
	dst := filepath.Join(h.workRoot, name)
	if err := os.MkdirAll(dst, 0o750); err != nil {
		return "", fmt.Errorf("create clone dir %s: %w", dst, err)
	}
	// Validate the clone path with the disposable workspace guard before
	// copying the seed fixture's own `.git` directory into it.
	if err := h.markAndGuardDisposable(dst); err != nil {
		return "", err
	}
	if err := os.RemoveAll(dst); err != nil {
		return "", fmt.Errorf("reset clone dir %s: %w", dst, err)
	}
	if err := copyDirectory(srcDir, dst); err != nil {
		return "", fmt.Errorf("clone %s to %s: %w", srcDir, dst, err)
	}
	marker := filepath.Join(dst, ".beadshx-disposable-fixture")
	if err := os.WriteFile(marker, []byte("disposable\n"), 0o600); err != nil {
		return "", fmt.Errorf("write disposable marker in %s: %w", dst, err)
	}
	return dst, nil
}

func (h *harness) cloneSeed(name string) (string, error) {
	return h.cloneFrom(h.seedDir, name)
}

func (h *harness) cloneEmptySeed(ctx context.Context, name string) (string, error) {
	if err := h.ensureEmptySeed(ctx); err != nil {
		return "", err
	}
	return h.cloneFrom(h.emptySeedDir, name)
}

func (h *harness) exportLogicalState(ctx context.Context, workspace, outPath string) error {
	cmd := exec.CommandContext(ctx, h.cfg.LogicalStateBin, "export", workspace)
	cmd.Env = h.cleanEnv()
	var stdoutBuf, stderrBuf bytes.Buffer
	cmd.Stdout = &stdoutBuf
	cmd.Stderr = &stderrBuf
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("logical-state export %s: %w\n%s", workspace, err, stderrBuf.String())
	}
	return os.WriteFile(outPath, stdoutBuf.Bytes(), 0o600)
}

func (h *harness) compareLogicalStates(ctx context.Context, leftState, rightState, since, until, rules, baselinePath string) (bool, string, error) {
	args := []string{"compare"}
	if rules != "" {
		args = append(args, "--rules", rules)
	}
	if since != "" {
		args = append(args, "--since", since)
	}
	if until != "" {
		args = append(args, "--until", until)
	}
	if baselinePath != "" {
		args = append(args, "--baseline", baselinePath)
	}
	args = append(args, leftState, rightState)

	cmd := exec.CommandContext(ctx, h.cfg.LogicalStateBin, args...)
	cmd.Env = h.cleanEnv()
	out, err := cmd.CombinedOutput()
	if err == nil {
		return true, string(out), nil
	}
	var exitErr *exec.ExitError
	if errors.As(err, &exitErr) && exitErr.ExitCode() == 1 {
		return false, string(out), nil
	}
	return false, string(out), fmt.Errorf("logical-state compare failed: %w\n%s", err, string(out))
}

func (h *harness) runDifferentialScenario(ctx context.Context, sc Scenario) CaseResult {
	res := CaseResult{
		Mode:          ModeDifferential,
		Scenario:      sc.Name,
		MilestoneTask: sc.MilestoneTask,
		ExpectedFail:  h.cfg.ExpectFail,
	}

	oracleDir, err := h.cloneSeed("diff-" + sc.Name + "-oracle")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	candDir, err := h.cloneSeed("diff-" + sc.Name + "-candidate")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}

	since := utcNowRFC3339()
	oracleGenID, candGenID := "", ""
	for _, step := range sc.EffectiveSteps() {
		var failure, detail string
		oracleGenID, candGenID, failure, detail = h.executeMatchedPair(ctx, step, oracleDir, candDir, oracleGenID, candGenID)
		if failure != "" {
			res.FailureReason = failure
			res.Detail = detail
			return h.finalizeScenarioResult(res)
		}
	}
	until := utcNowRFC3339()

	// Read back both mutated workspaces with the oracle to confirm the oracle
	// reads candidate-mutated databases identically without repair.
	for _, check := range sc.ReadbackChecks {
		oArgs := substituteArgs(check.Args, oracleGenID)
		cArgs := substituteArgs(check.Args, candGenID)
		oOut := h.runCLI(ctx, h.cfg.OracleBin, oracleDir, oArgs)
		cOut := h.runCLI(ctx, h.cfg.OracleBin, candDir, cArgs)
		if oOut.ExitCode != 0 || cOut.ExitCode != 0 || oOut.ExitCode != cOut.ExitCode {
			res.FailureReason = fmt.Sprintf("oracle readback %s exit mismatch: oracle-clone=%d candidate-clone=%d", check.Name, oOut.ExitCode, cOut.ExitCode)
			res.Detail = fmt.Sprintf("oracle stderr: %s\ncandidate stderr: %s", oOut.Stderr, cOut.Stderr)
			return h.finalizeScenarioResult(res)
		}
		oNorm := normalizeReadbackText(oOut.Stdout, oracleGenID)
		cNorm := normalizeReadbackText(cOut.Stdout, candGenID)
		if oNorm != cNorm {
			res.FailureReason = fmt.Sprintf("oracle readback %s stdout differs between oracle-clone and candidate-clone", check.Name)
			res.Detail = fmt.Sprintf("oracle-clone:\n%s\ncandidate-clone:\n%s", oNorm, cNorm)
			return h.finalizeScenarioResult(res)
		}

		// Also verify candidate reads its own mutated workspace identically.
		candSelf := h.runCLI(ctx, h.cfg.CandidateBin, candDir, cArgs)
		if candSelf.ExitCode != 0 {
			res.FailureReason = fmt.Sprintf("candidate readback %s failed (exit %d): %s", check.Name, candSelf.ExitCode, strings.TrimSpace(candSelf.Stderr))
			return h.finalizeScenarioResult(res)
		}
		if normalizeReadbackText(candSelf.Stdout, candGenID) != oNorm {
			res.FailureReason = fmt.Sprintf("candidate readback %s stdout differs from oracle-clone", check.Name)
			res.Detail = fmt.Sprintf("oracle-clone:\n%s\ncandidate-self:\n%s", oNorm, normalizeReadbackText(candSelf.Stdout, candGenID))
			return h.finalizeScenarioResult(res)
		}
	}

	oracleState := filepath.Join(h.workRoot, "diff-"+sc.Name+"-oracle.state.json")
	candState := filepath.Join(h.workRoot, "diff-"+sc.Name+"-candidate.state.json")
	if err := h.exportLogicalState(ctx, oracleDir, oracleState); err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	if err := h.exportLogicalState(ctx, candDir, candState); err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}

	rules := writeNormRules(sc.UsesGenID)
	equal, report, err := h.compareLogicalStates(ctx, oracleState, candState, since, until, rules, h.baseStatePath)
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	if !equal {
		res.FailureReason = "logical-state diff between oracle-clone and candidate-clone"
		res.Detail = strings.TrimSpace(report)
		return h.finalizeScenarioResult(res)
	}

	res.Passed = true
	return h.finalizeScenarioResult(res)
}

func (h *harness) runRoundTripScenario(ctx context.Context, sc Scenario) CaseResult {
	res := CaseResult{
		Mode:          ModeRoundTrip,
		Scenario:      sc.Name,
		MilestoneTask: sc.MilestoneTask,
		ExpectedFail:  h.cfg.ExpectFail,
	}

	refDir, err := h.cloneSeed("rt-" + sc.Name + "-ref")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	fwdDir, err := h.cloneSeed("rt-" + sc.Name + "-fwd")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	revDir, err := h.cloneSeed("rt-" + sc.Name + "-rev")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}

	steps := sc.EffectiveSteps()
	since := utcNowRFC3339()

	// Reference: pure oracle across every step.
	refGenID := ""
	refStepOutputs := make([]string, len(steps))
	for i, step := range steps {
		var out string
		refGenID, out, err = h.runStepExpectSuccess(ctx, h.cfg.OracleBin, refDir, step, refGenID)
		if err != nil {
			res.FailureReason = fmt.Sprintf("reference step %s failed: %v", step.Name, err)
			return h.finalizeScenarioResult(res)
		}
		if step.CheckOutput {
			refStepOutputs[i] = normalizeReadbackText(out, refGenID)
		}
	}

	// Forward alternating round trip: step 0 = candidate, step 1 = oracle, step 2 = candidate, ...
	fwdGenID := ""
	for i, step := range steps {
		bin := h.cfg.CandidateBin
		actorLabel := "candidate"
		if i%2 == 1 {
			bin = h.cfg.OracleBin
			actorLabel = "oracle"
		}
		var out string
		fwdGenID, out, err = h.runStepExpectSuccess(ctx, bin, fwdDir, step, fwdGenID)
		if err != nil {
			res.FailureReason = fmt.Sprintf("forward (%s step %s) failed: %v", actorLabel, step.Name, err)
			return h.finalizeScenarioResult(res)
		}
		if step.CheckOutput {
			got := normalizeReadbackText(out, fwdGenID)
			if got != refStepOutputs[i] {
				res.FailureReason = fmt.Sprintf("forward (%s step %s) normalized stdout differs from reference", actorLabel, step.Name)
				res.Detail = fmt.Sprintf("reference:\n%s\nforward:\n%s", refStepOutputs[i], got)
				return h.finalizeScenarioResult(res)
			}
		}
	}
	if failure := h.verifyDualReadback(ctx, sc, refDir, refGenID, fwdDir, fwdGenID, "forward"); failure != "" {
		res.FailureReason = failure
		return h.finalizeScenarioResult(res)
	}

	// Reverse alternating round trip: step 0 = oracle, step 1 = candidate, step 2 = oracle, ...
	revGenID := ""
	for i, step := range steps {
		bin := h.cfg.OracleBin
		actorLabel := "oracle"
		if i%2 == 1 {
			bin = h.cfg.CandidateBin
			actorLabel = "candidate"
		}
		var out string
		revGenID, out, err = h.runStepExpectSuccess(ctx, bin, revDir, step, revGenID)
		if err != nil {
			res.FailureReason = fmt.Sprintf("reverse (%s step %s) failed: %v", actorLabel, step.Name, err)
			return h.finalizeScenarioResult(res)
		}
		if step.CheckOutput {
			got := normalizeReadbackText(out, revGenID)
			if got != refStepOutputs[i] {
				res.FailureReason = fmt.Sprintf("reverse (%s step %s) normalized stdout differs from reference", actorLabel, step.Name)
				res.Detail = fmt.Sprintf("reference:\n%s\nreverse:\n%s", refStepOutputs[i], got)
				return h.finalizeScenarioResult(res)
			}
		}
	}
	if failure := h.verifyDualReadback(ctx, sc, refDir, refGenID, revDir, revGenID, "reverse"); failure != "" {
		res.FailureReason = failure
		return h.finalizeScenarioResult(res)
	}

	until := utcNowRFC3339()

	refState := filepath.Join(h.workRoot, "rt-"+sc.Name+"-ref.state.json")
	fwdState := filepath.Join(h.workRoot, "rt-"+sc.Name+"-fwd.state.json")
	revState := filepath.Join(h.workRoot, "rt-"+sc.Name+"-rev.state.json")
	for _, pair := range []struct{ dir, state string }{
		{refDir, refState},
		{fwdDir, fwdState},
		{revDir, revState},
	} {
		if err := h.exportLogicalState(ctx, pair.dir, pair.state); err != nil {
			res.FailureReason = err.Error()
			return h.finalizeScenarioResult(res)
		}
	}

	rules := writeNormRules(sc.UsesGenID)
	for _, cmp := range []struct {
		label string
		state string
	}{
		{"forward (candidate-first alternating)", fwdState},
		{"reverse (oracle-first alternating)", revState},
	} {
		equal, report, err := h.compareLogicalStates(ctx, refState, cmp.state, since, until, rules, h.baseStatePath)
		if err != nil {
			res.FailureReason = err.Error()
			return h.finalizeScenarioResult(res)
		}
		if !equal {
			res.FailureReason = fmt.Sprintf("round-trip %s logical state differs from pure-oracle reference", cmp.label)
			res.Detail = strings.TrimSpace(report)
			return h.finalizeScenarioResult(res)
		}
	}

	res.Passed = true
	return h.finalizeScenarioResult(res)
}

func (h *harness) runFaultProbe(ctx context.Context, probe FaultProbe) CaseResult {
	res := CaseResult{
		Mode:          ModeFaultInjection,
		Scenario:      probe.Name,
		Category:      probe.Category,
		MilestoneTask: probe.MilestoneTask,
		ExpectedFail:  h.cfg.ExpectFail && probe.AllowZeroExit,
	}

	finish := func(r CaseResult) CaseResult {
		if h.cfg.ExpectFail && probe.AllowZeroExit {
			return h.finalizeScenarioResult(r)
		}
		h.logCase(r)
		return r
	}

	oracleDir, err := h.cloneSeed("fault-" + probe.Name + "-oracle")
	if err != nil {
		res.FailureReason = err.Error()
		return finish(res)
	}

	preStatePath := h.baseStatePath
	var candDir string
	if len(probe.SetupSteps) > 0 {
		for _, setup := range probe.SetupSteps {
			if _, _, err := h.runStepExpectSuccess(ctx, h.cfg.OracleBin, oracleDir, setup, ""); err != nil {
				res.FailureReason = fmt.Sprintf("fault probe %s setup step %s failed: %v", probe.Name, setup.Name, err)
				return finish(res)
			}
		}
		preStatePath = filepath.Join(h.workRoot, "fault-"+probe.Name+"-pre.state.json")
		if err := h.exportLogicalState(ctx, oracleDir, preStatePath); err != nil {
			res.FailureReason = err.Error()
			return finish(res)
		}
		candDir, err = h.cloneFrom(oracleDir, "fault-"+probe.Name+"-candidate")
		if err != nil {
			res.FailureReason = err.Error()
			return finish(res)
		}
	} else {
		candDir, err = h.cloneSeed("fault-" + probe.Name + "-candidate")
		if err != nil {
			res.FailureReason = err.Error()
			return finish(res)
		}
	}

	oracleRes := h.runCLI(ctx, h.cfg.OracleBin, oracleDir, probe.Args)
	candRes := h.runCLI(ctx, h.cfg.CandidateBin, candDir, probe.Args)
	oCode := oracleRes.ExitCode
	cCode := candRes.ExitCode
	res.OracleExit = &oCode
	res.CandidateExit = &cCode

	if probe.ExpectedExitCode > 0 {
		if oracleRes.ExitCode != probe.ExpectedExitCode {
			res.FailureReason = fmt.Sprintf("fault probe %s expected oracle exit %d, got %d", probe.Name, probe.ExpectedExitCode, oracleRes.ExitCode)
			res.Detail = fmt.Sprintf("oracle stdout: %s\noracle stderr: %s", oracleRes.Stdout, oracleRes.Stderr)
			return finish(res)
		}
		if candRes.ExitCode != probe.ExpectedExitCode {
			res.FailureReason = fmt.Sprintf("fault probe %s exit code mismatch: want %d (oracle=%d), got candidate=%d", probe.Name, probe.ExpectedExitCode, oracleRes.ExitCode, candRes.ExitCode)
			res.Detail = fmt.Sprintf("oracle stderr: %s\ncandidate stderr: %s", oracleRes.Stderr, candRes.Stderr)
			return finish(res)
		}
	} else if probe.AllowZeroExit {
		if oracleRes.ExitCode != 0 {
			res.FailureReason = fmt.Sprintf("idempotent probe %s expected oracle exit 0, got %d", probe.Name, oracleRes.ExitCode)
			res.Detail = fmt.Sprintf("oracle stderr: %s", oracleRes.Stderr)
			return finish(res)
		}
		if candRes.ExitCode != oracleRes.ExitCode {
			res.FailureReason = fmt.Sprintf("idempotent probe %s exit code mismatch: oracle=%d candidate=%d", probe.Name, oracleRes.ExitCode, candRes.ExitCode)
			res.Detail = fmt.Sprintf("oracle stderr: %s\ncandidate stderr: %s", oracleRes.Stderr, candRes.Stderr)
			return finish(res)
		}
	} else {
		if oracleRes.ExitCode == 0 {
			res.FailureReason = fmt.Sprintf("fault probe %s unexpectedly exited 0 on oracle", probe.Name)
			res.Detail = oracleRes.Stdout
			return finish(res)
		}
		if candRes.ExitCode == 0 {
			res.FailureReason = fmt.Sprintf("fault probe %s unexpectedly exited 0 on candidate", probe.Name)
			res.Detail = candRes.Stdout
			return finish(res)
		}
		// Strict exit-code parity: candidate must match oracle's exact exit code
		// (not merely exit non-zero).
		if candRes.ExitCode != oracleRes.ExitCode {
			res.FailureReason = fmt.Sprintf("fault probe %s exit code mismatch: oracle=%d candidate=%d", probe.Name, oracleRes.ExitCode, candRes.ExitCode)
			res.Detail = fmt.Sprintf("oracle stderr: %s\ncandidate stderr: %s", oracleRes.Stderr, candRes.Stderr)
			return finish(res)
		}
	}

	candState := filepath.Join(h.workRoot, "fault-"+probe.Name+"-candidate.state.json")
	if err := h.exportLogicalState(ctx, candDir, candState); err != nil {
		res.FailureReason = err.Error()
		return finish(res)
	}

	if probe.AllowCoordinationTouch {
		oracleState := filepath.Join(h.workRoot, "fault-"+probe.Name+"-oracle.state.json")
		if err := h.exportLogicalState(ctx, oracleDir, oracleState); err != nil {
			res.FailureReason = err.Error()
			return finish(res)
		}
		equal, report, err := h.compareLogicalStates(ctx, oracleState, candState, "", "", "random-token", preStatePath)
		if err != nil {
			res.FailureReason = err.Error()
			return finish(res)
		}
		if !equal {
			res.FailureReason = fmt.Sprintf("probe %s post-state differs from oracle", probe.Name)
			res.Detail = strings.TrimSpace(report)
			return finish(res)
		}
		if err := assertZeroDomainMutationIgnoringCoord(preStatePath, candState); err != nil {
			res.FailureReason = fmt.Sprintf("probe %s mutated non-coordination database state on candidate: %v", probe.Name, err)
			return finish(res)
		}
	} else {
		// Exact comparison (ZERO normalization rules): a refused, failed, or
		// idempotent write must not leave any row change, duplicate audit event,
		// dirty working set, or extra commit.
		equal, report, err := h.compareLogicalStates(ctx, preStatePath, candState, "", "", "", "")
		if err != nil {
			res.FailureReason = err.Error()
			return finish(res)
		}
		if !equal {
			res.FailureReason = fmt.Sprintf("failed write %s mutated logical database state on candidate", probe.Name)
			res.Detail = strings.TrimSpace(report)
			return finish(res)
		}
	}

	res.Passed = true
	return finish(res)
}

func (h *harness) runQualificationDrill(ctx context.Context, drill QualificationDrill) CaseResult {
	switch drill.Name {
	case "concurrent-claim-race":
		return h.runConcurrentClaimRace(ctx, drill)
	case "export-import-roundtrip":
		return h.runExportImportRoundTrip(ctx, drill)
	case "backup-restore-drill":
		return h.runBackupRestoreDrill(ctx, drill)
	default:
		res := CaseResult{
			Mode:          ModeQualification,
			Scenario:      drill.Name,
			Category:      drill.Category,
			MilestoneTask: drill.MilestoneTask,
			ExpectedFail:  h.cfg.ExpectFail,
			FailureReason: fmt.Sprintf("unknown qualification drill %q", drill.Name),
		}
		return h.finalizeScenarioResult(res)
	}
}

func (h *harness) runConcurrentClaimRace(ctx context.Context, drill QualificationDrill) CaseResult {
	res := CaseResult{
		Mode:          ModeQualification,
		Scenario:      drill.Name,
		Category:      drill.Category,
		MilestoneTask: drill.MilestoneTask,
		ExpectedFail:  h.cfg.ExpectFail,
		BinaryRoles: map[string]string{
			"contenders": "candidate (2 concurrent processes)",
			"readers":    "oracle+candidate",
			"reference":  "oracle",
		},
	}

	raceDir, err := h.cloneSeed("drill-concurrent-claim-race")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	refDir, err := h.cloneSeed("drill-concurrent-claim-race-ref")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}

	since := utcNowRFC3339()

	actors := [2]string{"race-worker-a", "race-worker-b"}
	var results [2]execResult
	start := make(chan struct{})
	var wg sync.WaitGroup
	wg.Add(2)
	for i := 0; i < 2; i++ {
		go func(idx int) {
			defer wg.Done()
			<-start
			results[idx] = h.runCLI(ctx, h.cfg.CandidateBin, raceDir, []string{
				"--actor", actors[idx], "update", "test-aaa", "--claim", "--json",
			})
		}(i)
	}
	close(start)
	wg.Wait()

	winners := 0
	winnerActor := ""
	for i := 0; i < 2; i++ {
		if results[i].ExitCode == 0 {
			winners++
			winnerActor = actors[i]
		}
	}
	if winners != 1 {
		res.FailureReason = fmt.Sprintf("expected strictly 1 concurrent claim winner, got %d (worker-a=%d worker-b=%d)",
			winners, results[0].ExitCode, results[1].ExitCode)
		res.Detail = fmt.Sprintf("worker-a stderr: %s\nworker-b stderr: %s", results[0].Stderr, results[1].Stderr)
		return h.finalizeScenarioResult(res)
	}

	// Execute a clean single-winner claim on the oracle reference clone.
	refRes := h.runCLI(ctx, h.cfg.OracleBin, refDir, []string{
		"--actor", winnerActor, "update", "test-aaa", "--claim", "--json",
	})
	if refRes.ExitCode != 0 {
		res.FailureReason = fmt.Sprintf("reference oracle claim for winner %s failed (exit %d): %s",
			winnerActor, refRes.ExitCode, strings.TrimSpace(refRes.Stderr))
		return h.finalizeScenarioResult(res)
	}
	until := utcNowRFC3339()

	// Verify dual readback parity on the contended workspace and validate
	// claimed assignee, status, and single claimed event.
	readbacks := []CommandStep{
		{Name: "show-aaa", Args: []string{"show", "test-aaa", "--json"}},
		{Name: "events-aaa", Args: []string{"history", "test-aaa", "--events", "--json"}},
		{Name: "ready", Args: []string{"ready", "--json"}},
	}
	var showRaw, eventsRaw string
	for _, rb := range readbacks {
		oOut := h.runCLI(ctx, h.cfg.OracleBin, raceDir, rb.Args)
		cOut := h.runCLI(ctx, h.cfg.CandidateBin, raceDir, rb.Args)
		if oOut.ExitCode != 0 || cOut.ExitCode != 0 {
			res.FailureReason = fmt.Sprintf("concurrent claim readback %s failed (oracle=%d candidate=%d)", rb.Name, oOut.ExitCode, cOut.ExitCode)
			res.Detail = fmt.Sprintf("oracle stderr: %s\ncandidate stderr: %s", oOut.Stderr, cOut.Stderr)
			return h.finalizeScenarioResult(res)
		}
		if normalizeReadbackText(oOut.Stdout, "") != normalizeReadbackText(cOut.Stdout, "") {
			res.FailureReason = fmt.Sprintf("concurrent claim readback %s differs between oracle and candidate", rb.Name)
			return h.finalizeScenarioResult(res)
		}
		if rb.Name == "show-aaa" {
			showRaw = oOut.Stdout
		}
		if rb.Name == "events-aaa" {
			eventsRaw = oOut.Stdout
		}
	}

	if err := assertClaimWinnerShow(showRaw, winnerActor); err != nil {
		res.FailureReason = fmt.Sprintf("concurrent claim show validation failed: %v", err)
		res.Detail = showRaw
		return h.finalizeScenarioResult(res)
	}
	if err := assertSingleClaimedEvent(eventsRaw, winnerActor); err != nil {
		res.FailureReason = fmt.Sprintf("concurrent claim events validation failed: %v", err)
		res.Detail = eventsRaw
		return h.finalizeScenarioResult(res)
	}

	raceState := filepath.Join(h.workRoot, "drill-race.state.json")
	refState := filepath.Join(h.workRoot, "drill-race-ref.state.json")
	if err := h.exportLogicalState(ctx, raceDir, raceState); err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	if err := h.exportLogicalState(ctx, refDir, refState); err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	equal, report, err := h.compareLogicalStates(ctx, refState, raceState, since, until, writeNormRules(false), h.baseStatePath)
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	if !equal {
		res.FailureReason = "concurrent claim race logical state differs from single-winner oracle reference"
		res.Detail = strings.TrimSpace(report)
		return h.finalizeScenarioResult(res)
	}

	res.Passed = true
	return h.finalizeScenarioResult(res)
}

func (h *harness) runExportImportRoundTrip(ctx context.Context, drill QualificationDrill) CaseResult {
	res := CaseResult{
		Mode:          ModeQualification,
		Scenario:      drill.Name,
		Category:      drill.Category,
		MilestoneTask: drill.MilestoneTask,
		ExpectedFail:  h.cfg.ExpectFail,
		BinaryRoles: map[string]string{
			"mutator":    "candidate",
			"exporter":   "candidate+oracle",
			"importer":   "candidate+oracle (all 4 directions)",
			"comparison": "logical-state",
		},
	}

	srcDir, err := h.cloneSeed("drill-export-import-src")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}

	// Mutate the source workspace exclusively with candidate (bdhx).
	mutations := []CommandStep{
		{Name: "create", Args: []string{"create", "Export roundtrip issue", "--id", "test-exp1", "--priority", "1", "--description", "Export roundtrip body", "--notes", "Initial export notes", "--json"}},
		{Name: "update", Args: []string{"update", "test-exp1", "--priority", "0", "--append-notes", "appended note", "--json"}},
		{Name: "comment-add", Args: []string{"comments", "add", "test-exp1", "Export roundtrip comment", "--json"}},
		{Name: "label-add", Args: []string{"label", "add", "test-exp1", "exported,m09", "--json"}},
		{Name: "dep-add", Args: []string{"dep", "add", "test-bbb", "test-exp1", "--json"}},
	}
	for _, step := range mutations {
		if _, _, err := h.runStepExpectSuccess(ctx, h.cfg.CandidateBin, srcDir, step, ""); err != nil {
			res.FailureReason = fmt.Sprintf("source mutation %s failed on candidate: %v", step.Name, err)
			return h.finalizeScenarioResult(res)
		}
	}

	candExport := h.runCLI(ctx, h.cfg.CandidateBin, srcDir, []string{"export", "--all"})
	if candExport.ExitCode != 0 || strings.TrimSpace(candExport.Stdout) == "" {
		res.FailureReason = fmt.Sprintf("candidate export --all failed (exit %d): %s", candExport.ExitCode, strings.TrimSpace(candExport.Stderr))
		return h.finalizeScenarioResult(res)
	}
	oracleExport := h.runCLI(ctx, h.cfg.OracleBin, srcDir, []string{"export", "--all"})
	if oracleExport.ExitCode != 0 {
		res.FailureReason = fmt.Sprintf("oracle export --all failed (exit %d): %s", oracleExport.ExitCode, strings.TrimSpace(oracleExport.Stderr))
		return h.finalizeScenarioResult(res)
	}
	if candExport.Stdout != oracleExport.Stdout {
		res.FailureReason = "export --all stdout differs between candidate and oracle on candidate-mutated workspace"
		return h.finalizeScenarioResult(res)
	}

	dstRef, err := h.cloneEmptySeed(ctx, "drill-export-import-ref")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	dstCand, err := h.cloneEmptySeed(ctx, "drill-export-import-cand")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	dstC2O, err := h.cloneEmptySeed(ctx, "drill-export-import-c2o")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	dstO2C, err := h.cloneEmptySeed(ctx, "drill-export-import-o2c")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}

	since := utcNowRFC3339()
	imports := []struct {
		label string
		bin   string
		dir   string
		data  string
	}{
		{"oracle->oracle", h.cfg.OracleBin, dstRef, oracleExport.Stdout},
		{"candidate->candidate", h.cfg.CandidateBin, dstCand, candExport.Stdout},
		{"candidate->oracle", h.cfg.OracleBin, dstC2O, candExport.Stdout},
		{"oracle->candidate", h.cfg.CandidateBin, dstO2C, oracleExport.Stdout},
	}
	for _, imp := range imports {
		out := h.runCLIWithStdin(ctx, imp.bin, imp.dir, []string{"import", "-"}, []byte(imp.data))
		if out.ExitCode != 0 {
			res.FailureReason = fmt.Sprintf("import - (%s) failed (exit %d): %s", imp.label, out.ExitCode, strings.TrimSpace(out.Stderr))
			return h.finalizeScenarioResult(res)
		}
	}
	until := utcNowRFC3339()

	// Verify zero data loss via re-export parity on every destination.
	wantJSONL := normalizeJSONL(candExport.Stdout)
	for _, imp := range imports {
		reCand := h.runCLI(ctx, h.cfg.CandidateBin, imp.dir, []string{"export", "--all"})
		reOracle := h.runCLI(ctx, h.cfg.OracleBin, imp.dir, []string{"export", "--all"})
		if reCand.ExitCode != 0 || reOracle.ExitCode != 0 {
			res.FailureReason = fmt.Sprintf("re-export (%s) failed (candidate=%d oracle=%d)", imp.label, reCand.ExitCode, reOracle.ExitCode)
			return h.finalizeScenarioResult(res)
		}
		if reCand.Stdout != reOracle.Stdout {
			res.FailureReason = fmt.Sprintf("re-export (%s) differs between candidate and oracle", imp.label)
			return h.finalizeScenarioResult(res)
		}
		if normalizeJSONL(reCand.Stdout) != wantJSONL {
			res.FailureReason = fmt.Sprintf("re-export (%s) lost or altered issue data compared to source export", imp.label)
			return h.finalizeScenarioResult(res)
		}
	}

	refState := filepath.Join(h.workRoot, "drill-expimp-ref.state.json")
	if err := h.exportLogicalState(ctx, dstRef, refState); err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	for _, target := range []struct {
		label string
		dir   string
		file  string
	}{
		{"candidate->candidate", dstCand, filepath.Join(h.workRoot, "drill-expimp-cand.state.json")},
		{"candidate->oracle", dstC2O, filepath.Join(h.workRoot, "drill-expimp-c2o.state.json")},
		{"oracle->candidate", dstO2C, filepath.Join(h.workRoot, "drill-expimp-o2c.state.json")},
	} {
		if err := h.exportLogicalState(ctx, target.dir, target.file); err != nil {
			res.FailureReason = err.Error()
			return h.finalizeScenarioResult(res)
		}
		equal, report, err := h.compareLogicalStates(ctx, refState, target.file, since, until, writeNormRules(false), h.emptyBaseStatePath)
		if err != nil {
			res.FailureReason = err.Error()
			return h.finalizeScenarioResult(res)
		}
		if !equal {
			res.FailureReason = fmt.Sprintf("export-import (%s) logical state differs from oracle->oracle reference", target.label)
			res.Detail = strings.TrimSpace(report)
			return h.finalizeScenarioResult(res)
		}
	}

	res.Passed = true
	return h.finalizeScenarioResult(res)
}

func (h *harness) runBackupRestoreDrill(ctx context.Context, drill QualificationDrill) CaseResult {
	backupBin := h.cfg.OracleBin
	backupRole := "oracle (candidate backup subcommand not yet registered)"
	candHelp := h.runCLI(ctx, h.cfg.CandidateBin, h.tmpDir, []string{"backup", "--help"})
	if candHelp.ExitCode == 0 && strings.Contains(candHelp.Stdout, "sync") && strings.Contains(candHelp.Stdout, "restore") {
		backupBin = h.cfg.CandidateBin
		backupRole = "candidate"
	}

	res := CaseResult{
		Mode:          ModeQualification,
		Scenario:      drill.Name,
		Category:      drill.Category,
		MilestoneTask: drill.MilestoneTask,
		ExpectedFail:  h.cfg.ExpectFail,
		BinaryRoles: map[string]string{
			"mutator":         "candidate",
			"backupSync":      backupRole,
			"backupRestore":   backupRole,
			"restoredReaders": "candidate+oracle",
			"reference":       "oracle",
		},
	}

	srcDir, err := h.cloneSeed("drill-backup-src")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	refSrcDir, err := h.cloneSeed("drill-backup-ref-src")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}

	since := utcNowRFC3339()

	mutations := []CommandStep{
		{Name: "create", Args: []string{"create", "Backup drill issue", "--id", "test-bk1", "--priority", "1", "--description", "Must survive Dolt backup and restore", "--json"}},
		{Name: "claim", Args: []string{"update", "test-bk1", "--claim", "--json"}},
		{Name: "comment-add", Args: []string{"comments", "add", "test-bk1", "Backup verification comment", "--json"}},
		{Name: "label-add", Args: []string{"label", "add", "test-bk1", "backup-drill,m09", "--json"}},
		{Name: "dep-add", Args: []string{"dep", "add", "test-bbb", "test-bk1", "--json"}},
	}
	for _, step := range mutations {
		if _, _, err := h.runStepExpectSuccess(ctx, h.cfg.CandidateBin, srcDir, step, ""); err != nil {
			res.FailureReason = fmt.Sprintf("backup source mutation %s failed on candidate: %v", step.Name, err)
			return h.finalizeScenarioResult(res)
		}
		if _, _, err := h.runStepExpectSuccess(ctx, h.cfg.OracleBin, refSrcDir, step, ""); err != nil {
			res.FailureReason = fmt.Sprintf("backup reference mutation %s failed on oracle: %v", step.Name, err)
			return h.finalizeScenarioResult(res)
		}
	}

	dstDir, err := h.cloneEmptySeed(ctx, "drill-backup-dst")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	refDstDir, err := h.cloneEmptySeed(ctx, "drill-backup-ref-dst")
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}

	backupStore := filepath.Join(h.workRoot, "drill-backup-store")
	refBackupStore := filepath.Join(h.workRoot, "drill-backup-ref-store")
	for _, dir := range []string{backupStore, refBackupStore} {
		if err := os.MkdirAll(dir, 0o750); err != nil {
			res.FailureReason = fmt.Errorf("create backup store dir: %w", err).Error()
			return h.finalizeScenarioResult(res)
		}
	}

	backupSteps := []struct {
		label string
		bin   string
		dir   string
		args  []string
	}{
		{"candidate-workspace backup init", backupBin, srcDir, []string{"backup", "init", backupStore}},
		{"candidate-workspace backup sync", backupBin, srcDir, []string{"backup", "sync"}},
		{"candidate-workspace backup restore --force", backupBin, dstDir, []string{"backup", "restore", "--force", backupStore}},
		{"reference backup init", h.cfg.OracleBin, refSrcDir, []string{"backup", "init", refBackupStore}},
		{"reference backup sync", h.cfg.OracleBin, refSrcDir, []string{"backup", "sync"}},
		{"reference backup restore --force", h.cfg.OracleBin, refDstDir, []string{"backup", "restore", "--force", refBackupStore}},
	}
	for _, st := range backupSteps {
		out := h.runCLI(ctx, st.bin, st.dir, st.args)
		if out.ExitCode != 0 {
			res.FailureReason = fmt.Sprintf("%s failed (exit %d): %s", st.label, out.ExitCode, strings.TrimSpace(out.Stderr))
			res.Detail = out.Stdout
			return h.finalizeScenarioResult(res)
		}
	}
	until := utcNowRFC3339()

	// Verify restored workspace reads back identically on candidate FIRST,
	// then oracle, and matches the pure-oracle restored reference.
	readChecks := []CommandStep{
		{Name: "show-bk1", Args: []string{"show", "test-bk1", "--json"}},
		{Name: "comments-bk1", Args: []string{"comments", "test-bk1", "--json"}},
		{Name: "label-list-bk1", Args: []string{"label", "list", "test-bk1", "--json"}},
		{Name: "dep-list-bbb", Args: []string{"dep", "list", "test-bbb", "--json"}},
		{Name: "list", Args: []string{"list", "--json"}},
	}
	for _, check := range readChecks {
		candOut := h.runCLI(ctx, h.cfg.CandidateBin, dstDir, check.Args)
		oracleOut := h.runCLI(ctx, h.cfg.OracleBin, dstDir, check.Args)
		refOut := h.runCLI(ctx, h.cfg.OracleBin, refDstDir, check.Args)
		if candOut.ExitCode != 0 || oracleOut.ExitCode != 0 || refOut.ExitCode != 0 {
			res.FailureReason = fmt.Sprintf("restored readback %s failed (cand=%d oracle=%d ref=%d)", check.Name, candOut.ExitCode, oracleOut.ExitCode, refOut.ExitCode)
			res.Detail = fmt.Sprintf("cand stderr: %s\noracle stderr: %s\nref stderr: %s", candOut.Stderr, oracleOut.Stderr, refOut.Stderr)
			return h.finalizeScenarioResult(res)
		}
		want := normalizeReadbackText(refOut.Stdout, "")
		if normalizeReadbackText(candOut.Stdout, "") != want {
			res.FailureReason = fmt.Sprintf("candidate readback %s on restored DB differs from reference", check.Name)
			return h.finalizeScenarioResult(res)
		}
		if normalizeReadbackText(oracleOut.Stdout, "") != want {
			res.FailureReason = fmt.Sprintf("oracle readback %s on restored DB differs from reference", check.Name)
			return h.finalizeScenarioResult(res)
		}
	}

	dstState := filepath.Join(h.workRoot, "drill-backup-dst.state.json")
	refDstState := filepath.Join(h.workRoot, "drill-backup-ref-dst.state.json")
	if err := h.exportLogicalState(ctx, dstDir, dstState); err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	if err := h.exportLogicalState(ctx, refDstDir, refDstState); err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}

	equal, report, err := h.compareLogicalStates(ctx, refDstState, dstState, since, until, writeNormRules(false), h.baseStatePath)
	if err != nil {
		res.FailureReason = err.Error()
		return h.finalizeScenarioResult(res)
	}
	if !equal {
		res.FailureReason = "backup-restore logical state differs from pure-oracle reference"
		res.Detail = strings.TrimSpace(report)
		return h.finalizeScenarioResult(res)
	}

	res.Passed = true
	return h.finalizeScenarioResult(res)
}

func (h *harness) executeMatchedPair(ctx context.Context, step CommandStep, oracleDir, candDir, oracleGenID, candGenID string) (string, string, string, string) {
	oArgs := substituteArgs(step.Args, oracleGenID)
	cArgs := substituteArgs(step.Args, candGenID)

	oRes := h.runCLI(ctx, h.cfg.OracleBin, oracleDir, oArgs)
	cRes := h.runCLI(ctx, h.cfg.CandidateBin, candDir, cArgs)
	if oRes.ExitCode != 0 {
		return "", "", fmt.Sprintf("oracle step %s failed (exit %d): %s", step.Name, oRes.ExitCode, strings.TrimSpace(oRes.Stderr)), ""
	}
	if cRes.ExitCode != oRes.ExitCode {
		return "", "", fmt.Sprintf("step %s exit code mismatch: oracle=%d candidate=%d (candidate stderr: %s)", step.Name, oRes.ExitCode, cRes.ExitCode, strings.TrimSpace(cRes.Stderr)), ""
	}
	if step.CaptureStdoutID {
		oID := strings.TrimSpace(oRes.Stdout)
		cID := strings.TrimSpace(cRes.Stdout)
		if oID == "" || cID == "" {
			return "", "", fmt.Sprintf("step %s produced empty generated ID (oracle=%q candidate=%q)", step.Name, oID, cID), ""
		}
		oracleGenID = oID
		candGenID = cID
	}
	if step.CheckOutput {
		oNorm := normalizeReadbackText(oRes.Stdout, oracleGenID)
		cNorm := normalizeReadbackText(cRes.Stdout, candGenID)
		if oNorm != cNorm {
			return "", "", fmt.Sprintf("step %s normalized stdout differs between oracle and candidate", step.Name),
				fmt.Sprintf("oracle:\n%s\ncandidate:\n%s", oNorm, cNorm)
		}
	}
	return oracleGenID, candGenID, "", ""
}

func (h *harness) runStepExpectSuccess(ctx context.Context, binary, dir string, step CommandStep, genID string) (string, string, error) {
	args := substituteArgs(step.Args, genID)
	res := h.runCLI(ctx, binary, dir, args)
	if res.ExitCode != 0 {
		return "", "", fmt.Errorf("step %s exited %d (stderr: %s)", step.Name, res.ExitCode, strings.TrimSpace(res.Stderr))
	}
	if step.CaptureStdoutID {
		id := strings.TrimSpace(res.Stdout)
		if id == "" {
			return "", "", fmt.Errorf("step %s returned empty generated ID", step.Name)
		}
		return id, res.Stdout, nil
	}
	return genID, res.Stdout, nil
}

func (h *harness) verifyDualReadback(ctx context.Context, sc Scenario, refDir, refGenID, targetDir, targetGenID, direction string) string {
	for _, check := range sc.ReadbackChecks {
		refArgs := substituteArgs(check.Args, refGenID)
		targetArgs := substituteArgs(check.Args, targetGenID)

		refOut := h.runCLI(ctx, h.cfg.OracleBin, refDir, refArgs)
		if refOut.ExitCode != 0 {
			return fmt.Sprintf("%s reference oracle readback %s failed (exit %d)", direction, check.Name, refOut.ExitCode)
		}
		want := normalizeReadbackText(refOut.Stdout, refGenID)

		for _, reader := range []struct {
			name string
			bin  string
		}{
			{"oracle", h.cfg.OracleBin},
			{"candidate", h.cfg.CandidateBin},
		} {
			gotOut := h.runCLI(ctx, reader.bin, targetDir, targetArgs)
			if gotOut.ExitCode != 0 {
				return fmt.Sprintf("%s %s readback %s failed (exit %d: %s)", direction, reader.name, check.Name, gotOut.ExitCode, strings.TrimSpace(gotOut.Stderr))
			}
			got := normalizeReadbackText(gotOut.Stdout, targetGenID)
			if got != want {
				return fmt.Sprintf("%s %s readback %s differs from pure-oracle reference", direction, reader.name, check.Name)
			}
		}
	}
	return ""
}

func (h *harness) finalizeScenarioResult(res CaseResult) CaseResult {
	if h.cfg.ExpectFail {
		if res.Passed {
			res.Passed = false
			res.FailureReason = "expected failure under --expect-fail, but scenario passed (promote this scenario to the passing set)"
		} else {
			res.Passed = true
		}
	}
	h.logCase(res)
	return res
}

func (h *harness) logCase(res CaseResult) {
	if h.stdout == nil {
		return
	}
	status := "PASS"
	if !res.Passed {
		status = "FAIL"
	} else if res.ExpectedFail {
		status = "EXPECTED_FAIL_OBSERVED"
	}
	if res.FailureReason != "" {
		_, _ = fmt.Fprintf(h.stdout, "[%s] %s/%s: %s\n", status, res.Mode, res.Scenario, h.redactText(res.FailureReason))
	} else {
		_, _ = fmt.Fprintf(h.stdout, "[%s] %s/%s\n", status, res.Mode, res.Scenario)
	}
	if !res.Passed && res.Detail != "" {
		lines := strings.Split(strings.TrimSpace(h.redactText(res.Detail)), "\n")
		const maxDetailLines = 12
		for i, line := range lines {
			if i >= maxDetailLines {
				_, _ = fmt.Fprintf(h.stdout, "       ... (%d more lines; pass --report for full output)\n", len(lines)-maxDetailLines)
				break
			}
			_, _ = fmt.Fprintf(h.stdout, "       %s\n", line)
		}
	}
}

func writeNormRules(usesGenID bool) string {
	if usesGenID {
		return "commit-hash,run-time,derived-row-id,random-token,generated-id"
	}
	return "commit-hash,run-time,derived-row-id,random-token"
}

func substituteArgs(args []string, genID string) []string {
	out := make([]string, len(args))
	for i, arg := range args {
		if genID != "" {
			out[i] = strings.ReplaceAll(arg, "{{gen_id}}", genID)
		} else {
			out[i] = arg
		}
	}
	return out
}

// normalizeReadbackText replaces dynamic generated IDs, wall-clock timestamps,
// derived comment/event IDs, row_lock/revision tokens, and elapsed lead times
// so oracle-vs-candidate JSON readback compares semantic fields deterministically
// while logical-state compares every underlying SQL column and commit graph.
func normalizeReadbackText(raw, genID string) string {
	text := raw
	if genID != "" {
		text = strings.ReplaceAll(text, genID, "<generated-id>")
	}
	var decoded any
	if err := json.Unmarshal([]byte(text), &decoded); err != nil {
		return text
	}
	scrubDynamicJSON(decoded, genID)
	canonical, err := json.Marshal(decoded)
	if err != nil {
		return text
	}
	return string(canonical)
}

func normalizeJSONL(raw string) string {
	lines := strings.Split(strings.TrimSpace(raw), "\n")
	out := make([]string, 0, len(lines))
	for _, line := range lines {
		trimmed := strings.TrimSpace(line)
		if trimmed == "" {
			continue
		}
		var obj map[string]any
		if err := json.Unmarshal([]byte(trimmed), &obj); err != nil {
			out = append(out, trimmed)
			continue
		}
		delete(obj, "row_lock")
		scrubDynamicJSON(obj, "")
		canonical, err := json.Marshal(obj)
		if err != nil {
			out = append(out, trimmed)
			continue
		}
		out = append(out, string(canonical))
	}
	return strings.Join(out, "\n")
}

func scrubDynamicJSON(v any, genID string) {
	switch node := v.(type) {
	case map[string]any:
		_, isEvent := node["event_type"]
		for k, val := range node {
			switch k {
			case "created_at", "updated_at", "started_at", "closed_at", "lease_expires_at", "heartbeat_at":
				if s, ok := val.(string); ok && s != "" {
					node[k] = "<timestamp>"
				}
			case "content_hash":
				if s, ok := val.(string); ok && s != "" {
					node[k] = "<hash>"
				}
			case "average_lead_time_hours":
				if _, ok := val.(float64); ok {
					node[k] = "<lead-time>"
				}
			case "revision", "row_lock":
				// Exposed from issues.row_lock / wisps.row_lock (random uint64
				// rewritten on each issue-row mutation, migration 0054). Preserve
				// zero vs non-zero so missing row_lock initialization still fails;
				// logical-state checks <kept> vs <fresh> against --baseline.
				if num, ok := val.(float64); ok && num != 0 {
					node[k] = "<revision>"
				}
			case "id":
				// Comment and event IDs are derived UUIDs/hashes that include created_at.
				if _, hasText := node["text"]; hasText {
					if _, hasAuthor := node["author"]; hasAuthor {
						node[k] = "<derived-comment-id>"
						continue
					}
				}
				if isEvent {
					if _, hasIssueID := node["issue_id"]; hasIssueID {
						node[k] = "<derived-event-id>"
						continue
					}
				}
			case "old_value", "new_value":
				if isEvent {
					if s, ok := val.(string); ok && (strings.HasPrefix(s, "{") || strings.HasPrefix(s, "[")) {
						node[k] = normalizeReadbackText(s, genID)
						continue
					}
				}
				scrubDynamicJSON(val, genID)
			default:
				scrubDynamicJSON(val, genID)
			}
		}
	case []any:
		allEvents := len(node) > 0
		for _, item := range node {
			scrubDynamicJSON(item, genID)
			m, ok := item.(map[string]any)
			if !ok {
				allEvents = false
				continue
			}
			if _, hasType := m["event_type"]; !hasType {
				allEvents = false
			} else if _, hasIssueID := m["issue_id"]; !hasIssueID {
				allEvents = false
			}
		}
		// Sort event arrays canonically after scrubbing so same-second ties
		// broken by derived event UUIDs do not create non-deterministic order diffs.
		if allEvents {
			sort.SliceStable(node, func(i, j int) bool {
				bi, _ := json.Marshal(node[i])
				bj, _ := json.Marshal(node[j])
				return string(bi) < string(bj)
			})
		}
	}
}

func assertClaimWinnerShow(raw, winner string) error {
	var items []map[string]any
	if err := json.Unmarshal([]byte(raw), &items); err != nil {
		return fmt.Errorf("decode show JSON: %w", err)
	}
	if len(items) != 1 {
		return fmt.Errorf("expected 1 issue from show, got %d", len(items))
	}
	if got, _ := items[0]["assignee"].(string); got != winner {
		return fmt.Errorf("assignee=%q, want %q", got, winner)
	}
	if got, _ := items[0]["status"].(string); got != "in_progress" {
		return fmt.Errorf("status=%q, want in_progress", got)
	}
	return nil
}

func assertSingleClaimedEvent(raw, winner string) error {
	var events []map[string]any
	if err := json.Unmarshal([]byte(raw), &events); err != nil {
		return fmt.Errorf("decode events JSON: %w", err)
	}
	claimed := 0
	for _, ev := range events {
		if t, _ := ev["event_type"].(string); t == "claimed" {
			claimed++
			if actor, _ := ev["actor"].(string); actor != winner {
				return fmt.Errorf("claimed event actor=%q, want %q", actor, winner)
			}
		}
	}
	if claimed != 1 {
		return fmt.Errorf("expected exactly 1 claimed event, got %d", claimed)
	}
	return nil
}

// assertZeroDomainMutationIgnoringCoord confirms that two logical-state JSON
// exports are byte-for-byte identical once local_metadata rows with prefix
// "dependency-coordination/v1/" are filtered out. Used strictly for idempotent
// close (where upstream's enforceClosePolicyForTargetInTx always touches its
// coordination shard before detecting status == closed).
func assertZeroDomainMutationIgnoringCoord(prePath, postPath string) error {
	//nolint:gosec // G304: state paths are created by the harness inside workRoot.
	preBytes, err := os.ReadFile(prePath)
	if err != nil {
		return fmt.Errorf("read pre-state: %w", err)
	}
	//nolint:gosec // G304: state paths are created by the harness inside workRoot.
	postBytes, err := os.ReadFile(postPath)
	if err != nil {
		return fmt.Errorf("read post-state: %w", err)
	}
	var preObj, postObj map[string]any
	if json.Unmarshal(preBytes, &preObj) != nil || json.Unmarshal(postBytes, &postObj) != nil {
		if !bytes.Equal(preBytes, postBytes) {
			return errors.New("non-JSON state files differ")
		}
		return nil
	}
	stripCoordRows(preObj)
	stripCoordRows(postObj)
	preCanon, err := json.Marshal(preObj)
	if err != nil {
		return err
	}
	postCanon, err := json.Marshal(postObj)
	if err != nil {
		return err
	}
	if !bytes.Equal(preCanon, postCanon) {
		return errors.New("domain tables, audit events, or Dolt revision changed")
	}
	return nil
}

func stripCoordRows(state map[string]any) {
	tables, ok := state["tables"].([]any)
	if !ok {
		return
	}
	for _, rawTable := range tables {
		tbl, ok := rawTable.(map[string]any)
		if !ok || tbl["name"] != "local_metadata" {
			continue
		}
		keyIdx := -1
		if cols, ok := tbl["columns"].([]any); ok {
			for i, rawCol := range cols {
				if col, ok := rawCol.(map[string]any); ok && col["name"] == "key" {
					keyIdx = i
					break
				}
			}
		}
		if keyIdx < 0 {
			continue
		}
		rows, ok := tbl["rows"].([]any)
		if !ok {
			continue
		}
		filtered := make([]any, 0, len(rows))
		for _, rawRow := range rows {
			row, ok := rawRow.([]any)
			if ok && keyIdx < len(row) {
				if key, ok := row[keyIdx].(string); ok && strings.HasPrefix(key, "dependency-coordination/v1/") {
					continue
				}
			}
			filtered = append(filtered, rawRow)
		}
		tbl["rows"] = filtered
	}
}

func utcNowRFC3339() string {
	return time.Now().UTC().Format(time.RFC3339)
}

func copyDirectory(src, dst string) error {
	var cmd *exec.Cmd
	if runtime.GOOS == "darwin" {
		cmd = exec.Command("cp", "-cR", src, dst)
	} else {
		cmd = exec.Command("cp", "-R", src, dst)
	}
	out, err := cmd.CombinedOutput()
	if err != nil && runtime.GOOS == "darwin" {
		// Fall back if cross-device clonefile is unavailable.
		_ = os.RemoveAll(dst)
		cmd = exec.Command("cp", "-R", src, dst)
		out, err = cmd.CombinedOutput()
	}
	if err != nil {
		return fmt.Errorf("cp %s -> %s: %w\n%s", src, dst, err, string(out))
	}
	return nil
}

func writeJSONFile(path string, value any) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o750); err != nil {
		return err
	}
	data, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return err
	}
	data = append(data, '\n')
	return os.WriteFile(path, data, 0o600)
}
