# WizeUp Workspace

Umbrella repository for the WizeUp multi-repo workspace. Shared workspace docs, agent rules, knowledge graph (`graphify-out/`), and bootstrap tooling live here, while each application maintains its own independent `.git` repository.

## Repositories

| Directory | Repository |
| --- | --- |
| `wizeup_backend` | `git@github.com:pxleviathan/wizeup-backend.git` |
| `wizeup_admin` | `git@github.com:wizeup-tech/wizeup-admin-panel.git` |
| `wizeup_web` | `git@github.com:wizeup-tech/wizeup_web.git` |
| `wizeup_mobile` | `git@github.com:pxleviathan/wizeup_app.git` |
| `designs/wizeup-designs` | `https://github.com/pxleviathan/wizeup-designs.git` |

## Bootstrap a Fresh Machine

```bash
git clone <this-repo-url> WizeUp
cd WizeUp
./setup.sh
```

To check `git status` across the root workspace and all sub-repositories:

```bash
./setup.sh --status
```
