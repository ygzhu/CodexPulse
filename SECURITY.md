# Security and privacy

Codex Pulse is an unofficial desktop enhancement. The launcher starts the installed ChatGPT executable with a private debugging pipe. Access to that pipe is powerful enough to inspect and control the app. Only run source or binaries you trust.

- The host attaches to the main frame of `app://-/index.html` pages. It loads local scripts in an isolated JavaScript world. The DOM is shared with the host application, so card contents can be visible to that page.
- Requests accept a thread ID or a new-chat quota lookup. The reader opens `~/.codex/state_5.sqlite` in read-only mode and trusts the rollout paths recorded there. Treat local Codex files as sensitive.
- The reader processes message bodies and tool output locally. Its response includes aggregate counts, the thread ID, model name, timing samples and quota snapshots. Tool groups use a fixed list of public labels. Other tool names, call IDs and tool arguments stay in the reader. The project adds no telemetry endpoint.
- Dependency setup contacts the configured Python package index and OpenAI’s public vocabulary host. Normal use relies on locally bundled dependencies. ChatGPT continues to make its own requests.

## Reporting a vulnerability

Use GitHub's private vulnerability reporting option under **Security** if enabled. If unavailable, open a minimal issue requesting a private contact channel. Leave technical details out of that issue. Never post raw logs, databases, cookies, API keys, full debug traffic or private conversations.
