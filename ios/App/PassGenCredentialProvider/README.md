# PassGen Credential Provider

Internal note:

- Password AutoFill support is required for PassGen Vault iOS releases.
- The extension advertises password and one-time-code capabilities through AuthenticationServices.
- TOTP visibility under iOS Settings > Passwords > Set Up Codes In depends on the iOS version and Apple-controlled settings UI. Do not bypass those restrictions.
- Shared App Group storage contains encrypted vault data and non-secret metadata only. Credentials are revealed only after Face ID or master password authentication.
- Appflow/App Store archives require separate provisioning profiles for `com.mdeploy.passgen` and `com.mdeploy.passgen.autofill` with App Groups and AutoFill Credential Provider enabled. Do not add Associated Domains unless both Appflow provisioning profiles are regenerated with that capability.
- The extension's own Info.plist needs `NSFaceIDUsageDescription`. Apple documents that Face ID is refused without it. The simulator does not enforce this, so check it on a device.
- Face ID and alerts must wait for `viewDidAppear`. iOS refuses both while the extension is still being presented.
- `ios/App/Shared` is compiled into both targets. `public_suffixes.txt` decides which hosts count as one website; refresh it from https://github.com/publicsuffix/list now and then.
- Run the matching tests on a Mac with the command at the top of `ios/App/SharedTests/main.swift`. The `iOS check` workflow runs them on pull requests.
