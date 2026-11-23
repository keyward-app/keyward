# Website outcomes

- [x] The responsive landing page presents the name Keyward, the exact tagline “Your vault keys, one host at a time”, a concise positioning statement and the fact that Keyward is a native macOS application.
- [x] The overview accurately presents Keyward as a Bitwarden/Vaultwarden-compatible vault client and does not add a login form, connect to a user's vault, or collect passwords or credentials.
- [x] A clear section explains the SSH agent and its “one host, one key” routing model.
- [x] A browser passkeys section describes only the capabilities stated in the project README.
- [x] An integrations section covers HashiCorp Vault, Kubernetes and Vaultwarden.
- [x] The homepage embeds the project's actual `@keyward/core` app UI from `ui/stand`, backed by its synthetic in-memory `DemoBackend`; preset buttons open the real Vault, SSH host, Kubernetes cluster, plugin-settings and action-preview screens. The preview uses the application's dark appearance and does not connect to a live account, host or cluster.
- [ ] Selecting a different demo preset fades the current screen out and the selected screen in, announces loading/loaded states, cancels superseded changes, avoids reloading the already-selected screen and respects reduced-motion preferences.
- [ ] At 720px and below, the desktop navigation becomes a compact sticky mobile header with a labeled Menu control and an adaptive dropdown. Links have 44px touch targets; the menu closes on link selection, outside click, Escape and return to desktop width.
- [x] The demo selector has a branded header, a clear synthetic-data badge, recognizable screen icons, keyboard-focus feedback and horizontal overflow support on small screens.
- [x] Existing application screenshots with fictional demonstration data are integrated into the related vault, SSH and plugin stories; each is responsive, captioned and opens at full size.
- [x] A visible transparency/security section states that the software is experimental, has not had an independent security audit, and the website must not be used to enter secrets.
- [x] The website states the macOS 14+ and Apple silicon requirements and gives source-installation instructions based on the README.
- [x] GitHub and documentation links appear at useful points on the page.
- [x] The deliverable is a fully responsive single-page information site with a local preview; it is not published publicly without separate confirmation.
- [ ] Serve the current site on the free Session-local port declared for this task and verify the rendered page, mobile menu and animated screen switch in the browser at desktop and mobile widths.
