# Synthetic PhotoKit payload verification

Run this from any directory on a Mac with Xcode 27 / the iOS 27 Simulator runtime installed:

```sh
"/Users/frank/Nextcloud/Entwicklung/tmp/ios-photo-bytes-phase1-recovery/ios-agent/Tests/ApplePhotosConnectorTests/run_reconciliation_photo_verification.sh" jpeg
```

Pass exactly one fixture kind: `jpeg`, `heic`, or `mov`. Each invocation creates a fresh run directory under `.build/recovery-20261028/photo-kit/run-*/` and a new isolated iPhone 18 Pro Max simulator. It generates and imports only the selected synthetic fixture into that simulator's Photos library, then grants Photos access to the app on that simulator. For HEIC, a synthetic JPEG is used only as a local conversion input and is not imported. The script generates a short-lived local test certificate, installs that certificate only into the new simulator's trust store, and pins the exact certificate in the XCTest transport. The TLS server binds to loopback only and stores captured synthetic PUT bodies inside the run's `capture/` directory.

The XCTest invokes the current production `PhotoLibraryModel.exportOriginal` resource selection and `WebDAVUploader.uploadWithTarget` path, computes SHA-256 and byte count from the exported staging file, sends that file with a real HTTPS PUT, and compares the capture server's independently computed byte count and SHA-256. The test target provider supplies a synthetic missing upload target; no Nextcloud server, account, production photos, or server completion endpoint is used. The capture URL never disables TLS validation: the simulator trusts the ephemeral test certificate, and the test transport pins its SHA-256 before evaluating the certificate trust.

The XCTest calls explicitly implemented `DAVTransport` overloads and checks that its progress overload is invoked exactly once for a PUT without falling back to the protocol's mutually delegating defaults. It then verifies that the local capture server received the PUT, and compares the server-computed byte count and SHA-256 to the staging file. On success, the complete result bundle is `.../PhotoKitPayloadVerification.xcresult`; detailed build/test output is `.../xcodebuild.log`; the received payload and its JSON receipt are in `.../capture`. The script verifies two passed tests, zero failures, zero skips, a completed XCTest result bundle, and exactly one complete captured PUT whose size and SHA-256 receipt match its bytes. It stops its capture server and shuts down only the new simulator. Existing simulator devices are not erased or reset. If a prerequisite fails, it exits before reporting a pass and prints the relevant output location.

Run the next fixture only after the previous invocation reports `PASS`:

```sh
"/Users/frank/Nextcloud/Entwicklung/tmp/ios-photo-bytes-phase1-recovery/ios-agent/Tests/ApplePhotosConnectorTests/run_reconciliation_photo_verification.sh" heic
"/Users/frank/Nextcloud/Entwicklung/tmp/ios-photo-bytes-phase1-recovery/ios-agent/Tests/ApplePhotosConnectorTests/run_reconciliation_photo_verification.sh" mov
```

## Scope of evidence

Separate successful invocations establish evidence for synthetic unedited JPEG, HEIC, and MOV assets. Each compares the exported staging file to a fully received PUT. They do not exercise Nextcloud prepare/complete or prove the complete reconciliation behavior. A physical iPhone, edited photos, RAW+JPEG, Live Photos, and iCloud-optimized originals remain **not tested**; they must not be enabled for automatic skipping based on these simulator results.

Earlier PhotoKit results are historical until this script succeeds on the reconstructed worktree. The test XCTest itself is skipped during the ordinary suite unless the script supplies its capture URL and certificate pin.
