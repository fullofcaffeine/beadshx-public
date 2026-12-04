package beadshx.store;

/**
	Upstream's nocgoEmbeddedErrMsg (cmd/bd/store_factory_nocgo.go:139-159),
	word for word: the error of every embedded store open in a build without
	CGO, which has no embedded Dolt (see EmbeddedStoreAccess.openRefusal).
	Upstream's pre-run prints it after `failed to open database: `.
**/
final NO_CGO_EMBEDDED_ERROR = "embedded Dolt requires a CGO build, but this bd binary was built with CGO_ENABLED=0.\n"
	+ "\n"
	+ "Three options:\n"
	+ "\n"
	+ "  1. Use the proxied dolt sql-server (no external server, no reinstall):\n"
	+ "       bd init --proxied-server\n"
	+ "     bd spawns a per-workspace proxy + child dolt sql-server under\n"
	+ "     .beads/dolt/ and manages their lifecycle for you.\n"
	+ "\n"
	+ "  2. Use external server mode (no reinstall needed):\n"
	+ "       bd init --server\n"
	+ "     Requires a running 'dolt sql-server'. See docs/architecture/dolt.md.\n"
	+ "\n"
	+ "  3. Reinstall with embedded-mode support:\n"
	+ "       brew install beads                              # macOS / Linux\n"
	+ "       npm install -g @beads/bd                        # any platform with Node\n"
	+ "       curl -fsSL https://raw.githubusercontent.com/steveyegge/beads/main/scripts/install.sh | bash\n"
	+ "\n"
	+ "See docs/getting-started/installation.md for the full comparison.";
