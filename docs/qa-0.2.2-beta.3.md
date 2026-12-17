# Orbit 0.2.2 Beta 3 verification

14 December 2026 · Apple silicon · macOS 27.2.1

- All 56 Swift tests passed. New tests check search, session restoration, revoked access, sign-out, invalid drafts, failed delivery and successful submission with an injected account service.
- The debug audit rendered 76 layouts. In one run of 50 warm tab layout and display requests, median time was 8.7 ms and the 95th percentile was 16.9 ms. These measurements cover local view work only.
- Reviewed the full-width tool tile and the signed-out and sample buyer panels. Account fixtures avoid Keychain and live mail. The sample screenshot uses a reserved example domain.
- Built the gated customer configuration and the ad hoc private beta. The package for this prerelease starts without a purchase. The customer app requires a verified session at launch.
- The [storefront tests](https://github.com/yifan117/orbit-website/tree/4816996/tests) passed all 14 checks. Simulations cover single-use codes, payment revocation, expired sessions, identity, message delivery retries and checkout. Browser checks covered a simulated buyer and the public waitlist state.

## Before launch

Verify actual Stripe checkout, code arrival, Keychain persistence across signed upgrades, expired and refunded access, inbox receipt and reply routing with controlled accounts. Confirm Developer ID signing and notarization. The customer login, email provider and receiving mailbox have not been tested together on production.
