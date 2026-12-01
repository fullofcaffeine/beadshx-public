# ADR 0011: M08 scope and the Dolt server test image

Status: accepted by the owner, fullofcaffeine, on 2026-12-01.

## Context

The read-only profile (M08) is nearly complete for embedded workspaces: the
parity suite compares about 3,300 real-database cases with upstream bd v1.2.1.
The remaining M08 tasks need a live Dolt server or a Haxe server connection.
The parity suite starts no Dolt server, and the hosted proxied lane
(`scripts/beadshx/test-proxied-readonly.sh`) starts upstream's own test image,
`dolthub/dolt-sql-server:2.2.0`, which upstream pins only by its movable tag.
ADR 0010 clause 5 lets the server, proxied, `--global` and shared-server reads
of `readonlyfacade` wait for the Haxe server session, so a server lane alone
would not close those tasks.

The owner asked for a review of the qualification scope (beadshx-m08-10) and
approved the decision below on 2026-12-01.

## Decision

1. **M08 scope.** BHX-M08-10 qualifies the read-only profile for embedded
   workspaces, and for the proxied-server command set that
   `scripts/beadshx/test-proxied-readonly.sh` compares. Parity of every other
   server-mode, proxied, shared-server and `--global` read moves to M13
   (BHX-M13-02, BHX-M13-09).
2. **Manifest.** The compatibility manifest records the read-only profile per
   storage mode. Embedded may be green. Server-mode and proxied stay "partial"
   and cite `limits.md` until M13 qualifies them. No text may call M08 green
   without naming the mode.
3. **Server image.** The only admitted Dolt server for tests is the Docker image
   `dolthub/dolt-sql-server:2.2.0`, the image that upstream v1.2.1 names in
   `internal/testutil/testdoltcommon.go`. `toolchain-locks.json` records its
   index digest and its linux/amd64 and linux/arm64 digests, the review date
   and that source line. Each lane that starts the image fails unless the local
   image has a locked digest. Upstream files are not edited.
4. **Limits.** The image is a test fixture. It is not a build input, and bdhx
   does not ship or need it. No `dolt` binary and no `latest` install script is
   admitted. A changed digest, another tag or another Dolt artifact is an owner
   question.
5. **PRD.** This record does not edit the PRD. It governs over "supported server
   fixtures" in BHX-M08-10 and "server-backed reads" in BHX-M08-05.

## Reviewed digests

The registry digests of `dolthub/dolt-sql-server:2.2.0` on 2026-12-01:

- index: `sha256:baf9449a54dc6572dc5d688386e6f45ecb9f76e5bc4869be429f450b90ffecb0`
- linux/amd64: `sha256:85232ce3343b1a8bcf409dd7bd97bb500690d37ba07115ece75ec0102fe2b268`
- linux/arm64: `sha256:f2e4401b0a07d1f1f785f5b9cc90cd338f59079993441c8e4d0c92118ad48fbb`

## Open question

Question 1 of the 2026-11-26 comment on beadshx-m08-10 stays open: whether the
writes that upstream makes during reads are accepted as recorded differences
for M08, or whether some must be implemented before M08 closes.
