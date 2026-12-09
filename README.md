# linux-setup

Set up a Linux machine after a fresh install, on **Fedora, Ubuntu, Pop!_OS or Arch**.

Every step is togglable, every failure offers retry / skip / drop-to-shell instead of
dying, and the run ends with a report of what worked, what didn't, and what you still
have to do by hand.

```bash
git clone https://github.com/tuzkituan/linux-setup.git ~/linux-setup && cd ~/linux-setup
./setup.sh                 # pick steps interactively
```

---

## Before you wipe the machine

Run this **first**, on the old install. It encrypts your SSH keys and git identity into a
single file — restore it later and GitHub still trusts the same keys, so there is nothing
to re-upload.

```bash
./setup.sh backup --out ~/Dropbox/machine.tar.gz.gpg
```

Keep that file somewhere that survives the reinstall. Then, on the fresh system:

```bash
./setup.sh restore ~/Dropbox/machine.tar.gz.gpg
```

The `ssh` step also does this automatically: if `BACKUP_BUNDLE` in `config/setup.conf`
points at an existing bundle it restores those keys, and only generates new ones if it
finds nothing.

---

## Usage

```
./setup.sh                     interactive step picker
./setup.sh --list              show every step for this distro
./setup.sh --base              just the required base (mirrors, upgrade, shell, git, ssh)
./setup.sh --dry-run --all     print what would happen, change nothing
./setup.sh --all --yes         unattended: no prompts, retry twice, keep going
./setup.sh --only git,ssh      just these steps
./setup.sh --skip spotify      everything except these
./setup.sh doctor              report what's installed, change nothing
./setup.sh backup / restore    see above
```

Useful extras: `--force` re-runs steps that look already done, `--help` for the full list.

### When something fails

The run stops on that step and asks:

```
➜ What now?  Google Chrome
   [r] retry   [s] skip   [e] shell (fix by hand, then re-verify)   [a] abort
```

`[e]` drops you into a shell; when you `exit`, the step is re-verified and the run
continues if it now passes. With `--yes` there is no prompt — it retries twice, records
the failure, and moves on. **One broken step never kills the run.**

---

## Steps

Steps marked `*` are the **required base** — package manager, system upgrade, shell,
and your git/SSH identities. They always sort to the top of the picker and always run
first, because everything else assumes them. Press `b` in the picker (or pass `--base`) to
select just those.

| Step | What you get |
|---|---|
| `mirrors` * | Package-manager tuning + nearest mirrors (dnf fastestmirror / your choice of Ubuntu mirror / reflector) |
| `upgrade` * | Full system upgrade, flags whether a reboot is needed |
| `shell` * | zsh (optionally with oh-my-zsh), bash or fish as the login shell, one managed PATH block |
| `git` * | git + gh, one identity or work/personal identities selected by clone URL |
| `ssh` * | One GitHub SSH key per git account, host aliases, known_hosts, optional key upload |
| `node` | nvm + Node LTS, corepack, bun |
| `rust` | rustup with the stable toolchain; refreshes the managed PATH so cargo is found |
| `android` | adb and fastboot, plus udev rules so phones work without root |
| `editors` | VS Code |
| `containers` | Podman and Distrobox |
| `tauri` | Tauri 2 build libraries (WebKitGTK, appindicator, librsvg, xdo, OpenSSL) |
| `gtkdev` | GTK 4 and libadwaita development headers |
| `aicli` | Claude Code |
| `nidm` | NIDM download manager, from its latest GitHub release package |
| `chrome` | Google Chrome |
| `edge` | Microsoft Edge |
| `cfwarp` | Cloudflare WARP (`warp-cli`) + the `warp-svc` service enabled |
| `spotify` | Spotify, from Flathub |
| `discord` | Discord, from Flathub |
| `telegram` | Telegram, from Flathub |

Configure everything in **`config/setup.conf`** — paths, tuning,
and which steps are on by default. That is the only file you should need to edit.

Personal choices are asked once, right after you pick the steps, and only for steps that will
actually run:

- `shell`: zsh, bash or fish, and for zsh whether to install oh-my-zsh
- `git` / `ssh`: one git account or two (personal + work), names and emails, SSH host aliases
  (two accounts only), the commit editor, and whether to upload the key with `gh`
- `mirrors` (Ubuntu only): keep the stock archive, try the `UBUNTU_MIRRORS` list, or a mirror URL

Each question suggests an answer, from what an earlier run left behind where there is one, so
Enter keeps it. Nothing personal is stored in the repo. To stop being asked, uncomment the
setting in `config/setup.conf`; unattended `--yes` runs take the suggestions and need only the
name and email, e.g. `GIT_PERSONAL_NAME=... GIT_PERSONAL_EMAIL=... ./setup.sh --yes`.

The default selection is currently just the required base; everything else ships deselected. Flip a `DEFAULT_<step>` back to `1` in
`config/setup.conf`, or pass `--only <step>`, when you want the rest of the machine.

---

## Two things this fixes

**Git identities that were never loaded.** Having `~/.gitconfig-work` and
`~/.gitconfig-personal` does nothing unless `~/.gitconfig` includes them. This wires them
up by *remote URL*, so identity follows how you cloned:

```ini
[includeIf "hasconfig:remote.*.url:git@github.com-work:*/**"]
	path = ~/.gitconfig-work
```

```bash
git clone git@github.com-work:acme/api.git       # -> your work name
git clone git@github.com-personal:me/app.git     # -> your personal name
```

The `:*/**` tail matters. Git matches these with wildmatch, where `**` only spans `/` when
it sits between slashes — `git@host:**` silently fails to match `git@host:org/repo.git`,
which is exactly the kind of bug that goes unnoticed until you've pushed to work with your
personal email. Needs git ≥ 2.36; older git falls back to directory rules automatically.

**PATH duplicating itself.** Vendor installers append to `.zshrc` every time they run.
Everything PATH-ish now lives in one marker-delimited block that gets *replaced* rather
than appended:

```
# >>> linux-setup managed block >>>
...
# <<< linux-setup managed block <<<
```

Anything outside the markers — your prompt, theme, aliases — is never touched. Run the
script twice and the file is byte-identical.

---

## Safety

- Refuses to run as root; asks for sudo once and keeps it warm
- Every file it edits is copied to `<file>.bak.<timestamp>` first
- **Never overwrites an existing SSH private key**, on generate or restore
- `--dry-run` is honest: verified to change nothing on disk
- Vendor install scripts are downloaded to a temp file and sanity-checked before running,
  not piped blind into a shell
- Logs and reports land in `logs/` (last 20 runs kept)

## Notes per distro

Fedora is the fully-tested path. The apt and pacman paths are implemented in full and
exercised in containers, but have not been run on real Ubuntu/Pop/Arch hardware.

- **Ubuntu** — the archive stays stock unless you answer `list` (the first reachable mirror in
  `UBUNTU_MIRRORS`, Vietnam-local as shipped) or give a mirror URL; `security.ubuntu.com` is left
  untouched so a lagging mirror can never delay a CVE fix. If no mirror answers, the stock archive stays.
- **Pop!_OS** — its repos are CDN-backed and pinned, so the mirror rewrite is deliberately
  skipped there; rewriting `system.sources` is a known way to break `pop-upgrade`.
- **Arch** — bootstraps `paru` from the AUR (needed for Chrome, Edge and VS Code).
- **Cloudflare WARP** — Cloudflare only publishes for a handful of releases. The step probes
  its repository first and refuses to add one that would 404, since a dead repo entry breaks
  every later `apt update` / `dnf` run; on a derivative it falls back to the nearest suite
  Cloudflare does build for.

Derivatives (Nobara, Mint, Manjaro, EndeavourOS, …) are mapped onto their parent and
flagged in the report as unverified.
