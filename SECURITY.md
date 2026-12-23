# Security

Weekly Reset reads quota locally through the `codex app-server` protocol and the `agy usage --json` CLI. It does not read session transcripts, private disk caches, or persisted usage snapshots.

Please report security issues privately through GitHub Security Advisories when available. If advisories are not enabled for the repository, open a minimal issue that asks for a private reporting channel and do not include exploit details in the public issue.

Useful report details:

- macOS version
- Weekly Reset version or commit
- Codex or Antigravity CLI path used by the resolver
- what data was exposed or what action occurred unexpectedly
- steps to reproduce, with secrets and account identifiers removed
