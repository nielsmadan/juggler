| `--staged` | Staged changes | `git diff --cached --name-only` |
| `--unpushed` | Files changed since the upstream merge base | `git diff --name-only '@{u}...HEAD'` |
| `--changed` | Unstaged changes | `git diff --name-only` |
