# Security

## Keep secrets out of git

- **Never commit `site.env`.** It holds your Healthchecks ping key and your ntfy topic. It is listed in `.gitignore`; the only env file that belongs in the repository is `site.env.example`, which contains no values.
- Also never commit CSV or log files, `data/` folders, or router/hub exports (they can contain device MAC addresses).
- The ntfy topic is a bearer secret: anyone who knows it can read and send to it. The Healthchecks ping key can ping every check in its project.

## If a key or topic leaks

1. **Healthchecks ping key:** Project Settings, regenerate the ping key, update `HC_PING_KEY` in `site.env`.
2. **Healthchecks API key (if you used one):** revoke it in Project Settings.
3. **ntfy topic:** set a new random `NTFY_TOPIC` in `site.env`, run `docker compose --env-file site.env up -d` again, and subscribe to the new topic on your phone.
4. **Git history:** removing a file in a new commit does not remove it from history. Rewrite history (for example with `git filter-repo`) or, for a young repository, delete and recreate it. Treat anything that was ever public as compromised and rotate it.

## Network exposure

The status page and Gatus bind to `127.0.0.1` only. Do not expose them with port forwarding or `tailscale funnel`. Use `tailscale serve` for private access.

## Reporting a vulnerability

Please report security issues privately using GitHub's "Report a vulnerability" feature on this repository (Security tab). Please do not open a public issue for a vulnerability.
