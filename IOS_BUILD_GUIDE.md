# Build the unsigned Velora IPA on GitHub Actions

The workflow `.github/workflows/unsigned.yml` builds an **unsigned arm64 `Velora-unsigned.ipa`** on a GitHub macOS runner with Xcode 16 and the iOS 18 SDK. You don't need a Mac.

## 1. Push this folder to a private GitHub repo

The folder is already a git repo, with one commit on `main`. `.gitignore` keeps `postgres-credentials.txt`, the PDFs and the PostgreSQL coursework out of it.

**Option A: GitHub CLI** (after `gh auth login` has finished):

```powershell
& "C:\Program Files\GitHub CLI\gh.exe" repo create velora --private --source . --push
```

**Option B: website.** Create an empty private repo named `velora` on github.com (no README), then:

```powershell
git remote add origin https://github.com/<your-username>/velora.git
```

```powershell
git push -u origin main
```

## 2. Run the workflow

Pushing to `main` starts it automatically (pushes that only change `.md` files are skipped). To start it by hand, go to **Actions → Velora Unsigned iOS IPA → Run workflow**.

It runs three jobs side by side:

| Job | What it does | Output |
|---|---|---|
| `core-tests` | `swift build`, `swift test` (20 tests: physics, rules, AI, league, career, transfers, events), replay determinism check, quick AI benchmark | `core-test-logs` artifact; benchmark tables as run notices |
| `ios-ipa` | `xcodebuild` Release, unsigned, `generic/platform=iOS`, arm64; checks the bundle (metallib, JSON data, Assets.car, arm64 slice); packages the IPA | **`Velora-unsigned-ipa`** artifact: `Velora-unsigned.ipa`, `Velora-unsigned.app.zip`, `SHA256SUMS.txt` |
| `simulator-launch` | Builds for the iOS Simulator, launches the app, auto-starts an 11v11 match and checks it plays, runs the goal camera, opens Career, Transfers and Events | Screenshots on the `ci-screenshots` branch and as an artifact; log lines as run notices |

The IPA job doesn't wait for the tests. If the app compiles, you get an IPA even when a test fails.

To see the latest screenshots without downloading anything, open the `ci-screenshots` branch on GitHub. They are taken in portrait orientation, so rotate them to view.

## 3. Download the IPA

Open the finished run, scroll to **Artifacts** and download **Velora-unsigned-ipa**. GitHub delivers it as a zip; the `.ipa` is inside.

To get a permanent download link, push a version tag. The IPA is then attached to a GitHub Release:

```powershell
git tag v1.0.0
```

```powershell
git push origin v1.0.0
```

## 4. Install on an iPhone

The IPA is **unsigned**, so iOS won't install it as-is. Sign it with one of these:

- **Sideloadly** or **AltStore** (free Apple ID; the app expires after 7 days), or
- your Apple Developer certificate and provisioning profile.

The app needs iOS 18.0 or later and runs in landscape only.

## 5. If the build fails

All three jobs have passed on every push since December 2026. If a later change breaks one:

1. Open the failed run. The **Summary** page lists the first compiler errors.
2. Download the `xcodebuild-log` or `core-test-logs` artifact.
3. Paste the errors to Claude, which will fix them. Then push again.
