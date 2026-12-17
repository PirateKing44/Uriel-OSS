# Contributing to Uriel

Use synthetic projects and test accounts. Never submit credentials, private server addresses, captured conversations, crash logs containing user data or signing profiles. Report security concerns through [SECURITY.md](SECURITY.md).

Work on a branch. Add tests for changed behavior, explain the change and list which checks you ran. Follow the local conventions in [AionUi](apps/aionui/AGENTS.md) and [AionCore](services/aioncore/AGENTS.md). Preserve license notices and mark modifications to imported code. See [.github/workflows/checks.yml](.github/workflows/checks.yml) for the frontend, backend, connector and Apple checks.

## Source review

Run `python3 scripts/check-source.py` with Gitleaks 8.30.1 from a full Git checkout. It checks tracked paths and scans committed history. The fixture list accepts only reviewed matches by rule, path, digest and count. Never add live credentials or blanket exceptions. Inspect the exact release archive separately, including images and nested archives.

## Release checklist

1. Require a reviewed commit, a clean working tree, passing automated checks and a fresh build account. Verify license coverage for all bundled resources and dependencies. Include applicable notices with the binaries.
2. Use the Mac build procedure in the README with a Developer ID Application identity in `URIELOSS_MAC_SIGN_IDENTITY` and a private scan list. Keep credentials outside the checkout. Run the isolated host smoke check. Confirm local setup, remote pairing, project access, approvals, logout, revocation and recovery with synthetic data on separate devices.
3. Inspect the DMG and both ZIPs after extraction. Check their contents against the verified build, ensuring there are no private identifiers or bundled credentials. Never submit an ad-hoc build for distribution.
4. Only after approval, configure `URIELOSS_NOTARY_KEY_PATH`, `URIELOSS_NOTARY_KEY_ID` and `URIELOSS_NOTARY_ISSUER` on the signing machine and run `scripts/notarize-macos-public-release.sh /absolute/release/path`. It sends artifacts to Apple. Verify the resulting checksums and Gatekeeper assessment. Test a fresh download on a different Mac.
5. Build and sign the iOS device archive separately using your own registered App ID. Verify the bundle identifier, capabilities, privacy declarations and endpoint behavior. Use a reviewed external TestFlight group. A Simulator ZIP cannot be installed on a phone.
6. Publish only reviewed source and verified, signed artifacts. Keep private operational history, deployment jobs and signing credentials separate from the repository. Test signed-out downloads, then add verified links to the README.
