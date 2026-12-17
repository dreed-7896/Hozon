# Working on this repository

## Branch policy

- All work happens on `main`. Do not create new branches (no feature, topic or `claude/*` branches).
- Commit directly on `main` and always push to `main` (`git push origin main`).
- If a push is rejected because `main` has new commits, pull and merge (or rebase your own unpushed commits) onto `origin/main`, then push to `main` again. Never force-push `main`.

Every push to `main` is built by the **Build and publish Hozon** workflow and published to the app source, so check that the build passes after pushing.
