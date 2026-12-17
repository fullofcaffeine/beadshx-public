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
	"strings"
	"time"
)

// Mode selects which verification passes the harness executes.
type Mode string

const (
	ModeDifferential   Mode = "differential"
	ModeRoundTrip      Mode = "roundtrip"
	ModeFaultInjection Mode = "fault-injection"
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
	Modes           []Mode
	ExpectFail      bool
	KeepWork        bool
	ReportPath      string
}

// CaseResult records the structured outcome of one differential, round-trip, or
// fault-injection verification case.
type CaseResult struct {
	Mode          Mode   `json:"mode"`
	Scenario      string `json:"scenario"`
	MilestoneTask string `json:"milestoneTask,omitempty"`
	Passed        bool   `json:"passed"`
	ExpectedFail  bool   `json:"expectedFail,omitempty"`
	FailureReason string `json:"failureReason,omitempty"`
	Detail        string `json:"detail,omitempty"`
}

// Summary is the machine-readable report emitted by the harness.
type Summary struct {
	SchemaVersion int          `json:"schemaVersion"`
	ExpectFail    bool         `json:"expectFail"`
	Total         int          `json:"total"`
	Passed        int          `json:"passed"`
	Failed        int          `json:"failed"`
	Cases         []CaseResult `json:"cases"`
}

type execResult struct {
	ExitCode int
	Stdout   string
	Stderr   string
}

type harness struct {
	cfg           Config
	workRoot      string
	homeDir       string
	configDir     string
	tmpDir        string
	seedDir       string
	baseStatePath string
	stdout        io.Writer
}

func runHarness(ctx context.Context, cfg Config, stdout io.Writer) (Summary, error) {
	var summary Summary
	summary.SchemaVersion = 1
	summary.ExpectFail = cfg.ExpectFail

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
		cfg:           cfg,
		workRoot:      workRoot,
		homeDir:       filepath.Join(workRoot, "home"),
		configDir:     filepath.Join(workRoot, "config"),
		tmpDir:        filepath.Join(workRoot, "tmp"),
		seedDir:       filepath.Join(workRoot, "seed"),
		baseStatePath: filepath.Join(workRoot, "base.state.json"),
		stdout:        stdout,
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
		modes = []Mode{ModeDifferential, ModeRoundTrip, ModeFaultInjection}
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
		default:
			return summary, fmt.Errorf("unknown mode %q", mode)
		}
	}

	for i := range summary.Cases {
		c := &summary.Cases[i]
		summary.Total++
		if c.Passed {
			summary.Passed++
		} else {
			summary.Failed++
		}
	}

	if cfg.ReportPath != "" {
		if err := writeJSONFile(cfg.ReportPath, summary); err != nil {
			return summary, fmt.Errorf("write report %s: %w", cfg.ReportPath, err)
		}
	}
	if summary.Failed > 0 {
		return summary, fmt.Errorf("%d of %d write-roundtrip checks failed", summary.Failed, summary.Total)
	}
	return summary, nil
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
	cmd := exec.CommandContext(ctx, binary, args...)
	cmd.Dir = dir
	cmd.Env = h.cleanEnv()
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

func (h *harness) prepareSeed(ctx context.Context) error {
	gitInitSteps := [][]string{
		{"init", "-q"},
		{"config", "user.name", "fixture"},
		{"config", "user.email", "fixture@example.invalid"},
	}
	for _, args := range gitInitSteps {
		cmd := exec.CommandContext(ctx, "git", args...)
		cmd.Dir = h.seedDir
		cmd.Env = h.cleanEnv()
		if out, err := cmd.CombinedOutput(); err != nil {
			return fmt.Errorf("git %v: %w\n%s", args, err, string(out))
		}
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

func (h *harness) cloneSeed(name string) (string, error) {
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
	if err := copyDirectory(h.seedDir, dst); err != nil {
		return "", fmt.Errorf("clone seed to %s: %w", dst, err)
	}
	marker := filepath.Join(dst, ".beadshx-disposable-fixture")
	if err := os.WriteFile(marker, []byte("disposable\n"), 0o600); err != nil {
		return "", fmt.Errorf("write disposable marker in %s: %w", dst, err)
	}
	return dst, nil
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

func (h *harness) compareLogicalStates(ctx context.Context, leftState, rightState, since, until string, rules string, useBaseline bool) (bool, string, error) {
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
	if useBaseline {
		args = append(args, "--baseline", h.baseStatePath)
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
	oracleGenID, candGenID, failure := h.executeMatchedPair(ctx, sc.PrimaryStep, oracleDir, candDir, "", "")
	if failure != "" {
		res.FailureReason = failure
		return h.finalizeScenarioResult(res)
	}
	_, _, failure = h.executeMatchedPair(ctx, sc.FollowUpStep, oracleDir, candDir, oracleGenID, candGenID)
	if failure != "" {
		res.FailureReason = failure
		return h.finalizeScenarioResult(res)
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
	equal, report, err := h.compareLogicalStates(ctx, oracleState, candState, since, until, rules, true)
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

	since := utcNowRFC3339()

	// Reference: oracle -> oracle.
	refGenID, err := h.runStepExpectSuccess(ctx, h.cfg.OracleBin, refDir, sc.PrimaryStep, "")
	if err != nil {
		res.FailureReason = fmt.Sprintf("reference primary step failed: %v", err)
		return h.finalizeScenarioResult(res)
	}
	if _, err := h.runStepExpectSuccess(ctx, h.cfg.OracleBin, refDir, sc.FollowUpStep, refGenID); err != nil {
		res.FailureReason = fmt.Sprintf("reference follow-up step failed: %v", err)
		return h.finalizeScenarioResult(res)
	}

	// Forward round trip: candidate -> oracle -> candidate/oracle readback.
	fwdGenID, err := h.runStepExpectSuccess(ctx, h.cfg.CandidateBin, fwdDir, sc.PrimaryStep, "")
	if err != nil {
		res.FailureReason = fmt.Sprintf("forward (candidate primary) failed: %v", err)
		return h.finalizeScenarioResult(res)
	}
	if _, err := h.runStepExpectSuccess(ctx, h.cfg.OracleBin, fwdDir, sc.FollowUpStep, fwdGenID); err != nil {
		res.FailureReason = fmt.Sprintf("forward (oracle follow-up on candidate-written DB) failed: %v", err)
		return h.finalizeScenarioResult(res)
	}
	if failure := h.verifyDualReadback(ctx, sc, refDir, refGenID, fwdDir, fwdGenID, "forward"); failure != "" {
		res.FailureReason = failure
		return h.finalizeScenarioResult(res)
	}

	// Reverse round trip: oracle -> candidate -> oracle/candidate readback.
	revGenID, err := h.runStepExpectSuccess(ctx, h.cfg.OracleBin, revDir, sc.PrimaryStep, "")
	if err != nil {
		res.FailureReason = fmt.Sprintf("reverse (oracle primary) failed: %v", err)
		return h.finalizeScenarioResult(res)
	}
	if _, err := h.runStepExpectSuccess(ctx, h.cfg.CandidateBin, revDir, sc.FollowUpStep, revGenID); err != nil {
		res.FailureReason = fmt.Sprintf("reverse (candidate follow-up on oracle-written DB) failed: %v", err)
		return h.finalizeScenarioResult(res)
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
		{"forward (candidate->oracle)", fwdState},
		{"reverse (oracle->candidate)", revState},
	} {
		equal, report, err := h.compareLogicalStates(ctx, refState, cmp.state, since, until, rules, true)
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
		Mode:     ModeFaultInjection,
		Scenario: probe.Name,
	}

	oracleDir, err := h.cloneSeed("fault-" + probe.Name + "-oracle")
	if err != nil {
		res.FailureReason = err.Error()
		h.logCase(res)
		return res
	}
	candDir, err := h.cloneSeed("fault-" + probe.Name + "-candidate")
	if err != nil {
		res.FailureReason = err.Error()
		h.logCase(res)
		return res
	}

	oracleRes := h.runCLI(ctx, h.cfg.OracleBin, oracleDir, probe.Args)
	if oracleRes.ExitCode == 0 {
		res.FailureReason = fmt.Sprintf("fault probe %s unexpectedly exited 0 on oracle", probe.Name)
		res.Detail = oracleRes.Stdout
		h.logCase(res)
		return res
	}
	candRes := h.runCLI(ctx, h.cfg.CandidateBin, candDir, probe.Args)
	if candRes.ExitCode == 0 {
		res.FailureReason = fmt.Sprintf("fault probe %s unexpectedly exited 0 on candidate", probe.Name)
		res.Detail = candRes.Stdout
		h.logCase(res)
		return res
	}

	// Exact comparison (ZERO normalization rules): a refused or failed write must
	// not leave any row change, audit event, dirty working set, or extra commit.
	candState := filepath.Join(h.workRoot, "fault-"+probe.Name+"-candidate.state.json")
	if err := h.exportLogicalState(ctx, candDir, candState); err != nil {
		res.FailureReason = err.Error()
		h.logCase(res)
		return res
	}
	equal, report, err := h.compareLogicalStates(ctx, h.baseStatePath, candState, "", "", "", false)
	if err != nil {
		res.FailureReason = err.Error()
		h.logCase(res)
		return res
	}
	if !equal {
		res.FailureReason = fmt.Sprintf("failed write %s mutated logical database state on candidate", probe.Name)
		res.Detail = strings.TrimSpace(report)
		h.logCase(res)
		return res
	}

	res.Passed = true
	h.logCase(res)
	return res
}

func (h *harness) executeMatchedPair(ctx context.Context, step CommandStep, oracleDir, candDir, oracleGenID, candGenID string) (string, string, string) {
	oArgs := substituteArgs(step.Args, oracleGenID)
	cArgs := substituteArgs(step.Args, candGenID)

	oRes := h.runCLI(ctx, h.cfg.OracleBin, oracleDir, oArgs)
	cRes := h.runCLI(ctx, h.cfg.CandidateBin, candDir, cArgs)
	if oRes.ExitCode != 0 {
		return "", "", fmt.Sprintf("oracle step %s failed (exit %d): %s", step.Name, oRes.ExitCode, strings.TrimSpace(oRes.Stderr))
	}
	if cRes.ExitCode != oRes.ExitCode {
		return "", "", fmt.Sprintf("step %s exit code mismatch: oracle=%d candidate=%d (candidate stderr: %s)", step.Name, oRes.ExitCode, cRes.ExitCode, strings.TrimSpace(cRes.Stderr))
	}
	if step.CaptureStdoutID {
		oID := strings.TrimSpace(oRes.Stdout)
		cID := strings.TrimSpace(cRes.Stdout)
		if oID == "" || cID == "" {
			return "", "", fmt.Sprintf("step %s produced empty generated ID (oracle=%q candidate=%q)", step.Name, oID, cID)
		}
		return oID, cID, ""
	}
	return oracleGenID, candGenID, ""
}

func (h *harness) runStepExpectSuccess(ctx context.Context, binary, dir string, step CommandStep, genID string) (string, error) {
	args := substituteArgs(step.Args, genID)
	res := h.runCLI(ctx, binary, dir, args)
	if res.ExitCode != 0 {
		return "", fmt.Errorf("step %s exited %d (stderr: %s)", step.Name, res.ExitCode, strings.TrimSpace(res.Stderr))
	}
	if step.CaptureStdoutID {
		id := strings.TrimSpace(res.Stdout)
		if id == "" {
			return "", fmt.Errorf("step %s returned empty generated ID", step.Name)
		}
		return id, nil
	}
	return genID, nil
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
		_, _ = fmt.Fprintf(h.stdout, "[%s] %s/%s: %s\n", status, res.Mode, res.Scenario, res.FailureReason)
	} else {
		_, _ = fmt.Fprintf(h.stdout, "[%s] %s/%s\n", status, res.Mode, res.Scenario)
	}
	if !res.Passed && res.Detail != "" {
		lines := strings.Split(strings.TrimSpace(res.Detail), "\n")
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

// normalizeReadbackText replaces dynamic generated IDs and JSON timestamps so
// oracle-vs-candidate JSON readback compares semantic issue/comment/label/dep
// fields deterministically while logical-state compares every underlying SQL
// column and commit graph.
func normalizeReadbackText(raw, genID string) string {
	text := raw
	if genID != "" {
		text = strings.ReplaceAll(text, genID, "<generated-id>")
	}
	var decoded any
	if err := json.Unmarshal([]byte(text), &decoded); err != nil {
		return text
	}
	scrubDynamicJSON(decoded)
	canonical, err := json.Marshal(decoded)
	if err != nil {
		return text
	}
	return string(canonical)
}

func scrubDynamicJSON(v any) {
	switch node := v.(type) {
	case map[string]any:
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
			case "revision":
				// Exposed from issues.row_lock / wisps.row_lock (random uint64
				// rewritten on each issue-row mutation, migration 0054). Preserve
				// zero vs non-zero so missing row_lock initialization still fails;
				// logical-state checks <kept> vs <fresh> against --baseline.
				if num, ok := val.(float64); ok && num != 0 {
					node[k] = "<revision>"
				}
			case "id":
				// Comment IDs are derived UUIDs/hashes that include created_at.
				if _, hasText := node["text"]; hasText {
					if _, hasAuthor := node["author"]; hasAuthor {
						node[k] = "<derived-comment-id>"
					}
				}
			default:
				scrubDynamicJSON(val)
			}
		}
	case []any:
		for _, item := range node {
			scrubDynamicJSON(item)
		}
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
