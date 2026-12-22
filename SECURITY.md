# Security policy

Slipstream is an early preview with access to sensitive desktop capabilities. Only the latest published preview is actively maintained; older builds are not separately supported.

## Reporting

Do not disclose vulnerabilities, captured screen/audio data or credentials in public issues. Use GitHub's private vulnerability reporting if enabled under the repository's Security tab. If unavailable, contact the maintainer privately via the contact information on the [maintainer's GitHub profile](https://github.com/teckedd-code2save). Include the affected build, macOS version, minimal reproduction, expected impact and any safe supporting evidence. Please allow time to investigate before public disclosure. No response-time guarantee or bounty is currently offered.

## Trust boundaries

The assistant requires explicit microphone, screen and accessibility permissions. Active window content is untrusted input. Computer actions need confirmation and fresh target validation. Do not grant System & App Protection Override. The local model process uses loopback with a minimal environment and restricted browser origins, but other local processes with machine access are outside the threat model. Downloads contact model registries; no cloud inference is implemented.

Preview DMGs are ad-hoc signed and are not notarized. Verify release checksums and install only builds you trust. Local self-signed builds from `scripts/local-signing.sh` are for development on your own Mac only. Production distribution requires Developer ID signing, notarization, device validation and a security review.
