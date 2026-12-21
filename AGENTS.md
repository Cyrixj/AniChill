# Working on AniChill

- `rebuild/1.0` replaces the 0.x app. `main` holds the old release; don't merge into it without the owner's explicit approval, and never force-push. The root `repository.json` belongs to the old release.
- There is no local Mac: GitHub Actions is the compiler. Batch changes, push, then read the `AniChill` workflow. The `screenshots` artifact shows every main screen.
- `docs/STATUS.md` is the checkpoint: update it whenever something is finished, verified or found broken. Keep simulated, simulator and physical-device results apart.
- After editing `Modules/open-cinema`, run `Tools/pack_module.sh open-cinema`.
- Deliver the `.ipa` itself, not a ZIP around it.
- Test sources only with content that is clearly allowed: Open Cinema, the DW Live module, or files in `Fixtures`. Don't add site-specific workarounds for third-party modules.
