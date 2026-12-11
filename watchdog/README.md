# Website watchdog

A small Docker project ("site-watchdog" in hPanel Docker Manager) that checks the websites on the VPS every minute.

What it fixes by itself:
- A watched container that stopped (qindiaglobal web/app, bhikshuk site): starts it. Running containers are never touched.
- The web server (Caddy) losing bhikshuk.com's network: reconnects it, with no downtime.
- A site with a certificate error for 4 min: gentle `caddy reload --force` (no restart).
- A site returning errors (5xx or no answer) for 5 min: restarts only that site's own container.
- The web server not answering at all for 3 min: restarts it (every site is already down then).

Each fix has a cool-down so it never loops. Alerts go to the ntfy topic in `NTFY_TOPIC`.

`docker-compose.yml` is what is deployed (paste its text, not a GitHub link: a link makes Docker Manager use the repo's root compose). It downloads `watchdog.sh` from a pinned commit; to change the script, commit it and update the hash.
