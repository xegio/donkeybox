# Release notes

Versioning: `MAJOR.MINOR.PATCH-alpha` while nothing is tested on the real laptop. Current version is in `VERSION`.
Earlier work (the hand-built recovery stick and unattended ISO, Dec 6–8 2026) came before this repo and isn't tracked here.

## 0.1.0-alpha (2026-12-08)
- Repo created (private). Plan agreed: Windows Stage 0 only builds the stick and reboots; Ubuntu live session does everything else.
- Staging is a temporary partition, deleted at the end and replaced by the exFAT exchange partition.
- macOS VM in v1.
- Sample unattended XML from Beast's working file: product key removed (generator link set to Firmware edition), password replaced by a placeholder, VM-only warning added.
- `.gitignore` blocks MSDM tables, keys, ISOs and WIMs.
- No working script yet. Everything UNTESTED.
