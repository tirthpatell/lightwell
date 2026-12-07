# Security Policy

## Supported Versions

Security fixes are applied to the latest minor release on the `main` branch.

| Version | Supported |
| ------- | --------- |
| `1.0.x` | Yes       |

## Reporting a Vulnerability

Please **do not** report security vulnerabilities through public issues or pull requests.

Instead, report vulnerabilities privately using **GitHub Security Advisories** ("Report a vulnerability" under the repository's **Security** tab) or by contacting the repository maintainer directly.

Please include as much detail as possible:
- Affected component (`LightwellCore`, `LightwellApple`, `App`, `Widgets`, `ShareExtension`)
- Steps to reproduce or proof of concept
- Potential impact and suggested mitigation, if known

We aim to acknowledge reports within 72 hours and coordinate a fix before public disclosure.

## Security & Privacy Notes

- **Zero telemetry:** Lightwell makes network requests only to the self-hosted Immich server URL(s) configured by the user.
- **Credential storage:** Immich access tokens and API keys are stored in the iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) and shared only with the bundled Share Extension via a scoped Keychain Access Group.
- **Local network access (`NSAppTransportSecurity`):** Because self-hosted Immich instances frequently run over private LAN HTTP endpoints or reverse proxies, the app permits local/arbitrary transport connections so users can connect to their own LAN servers. Using HTTPS (e.g., via TLS reverse proxy or Tailscale/WireGuard) is strongly recommended for remote/external endpoints.
- **Biometric lock:** Optional Face ID / Touch ID app lock protects access on unlock/foreground resume.
