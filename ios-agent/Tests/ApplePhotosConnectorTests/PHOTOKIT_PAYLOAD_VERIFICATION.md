# Synthetic PhotoKit payload verification

Run this from any directory on a Mac with Xcode 27 / the iOS 27 Simulator runtime installed:

```sh
"/Users/frank/Entwicklung/worktrees/ios-photo-bytes-phase1-recovery/ios-agent/Tests/ApplePhotosConnectorTests/run_reconciliation_photo_verification.sh"
```

Each invocation creates a fresh run directory under `.build/recovery-20261028/photo-kit/run-*/`, synthetic JPEG, HEIC, and MOV files inside it, and a new isolated iPhone 18 Pro Max simulator. It imports only those files into that simulator's Photos library and grants Photos access to the app on that simulator. It generates a short-lived local test certificate, installs that certificate only into the new simulator's trust store, and pins the exact certificate in the XCTest transport. The TLS server binds to loopback only and stores captured synthetic PUT bodies inside the run's `capture/` directory.

The XCTest invokes the current production `PhotoLibraryModel.exportOriginal` resource selection and `WebDAVUploader.uploadWithTarget` path, computes SHA-256 and byte count from the exported staging file, sends that file with a real HTTPS PUT, and compares the capture server's independently computed byte count and SHA-256. The test target provider supplies a synthetic missing upload target; no Nextcloud server, account, production photos, or server completion endpoint is used. The capture URL never disables TLS validation: the simulator trusts the ephemeral test certificate, and the test transport pins its SHA-256 before evaluating the certificate trust.

On success, the result bundle with XCTest attachments is `.../PhotoKitPayloadVerification.xcresult`; detailed build output is `.../xcodebuild.log`; received files and server receipts are in `.../capture`. The script also verifies the result bundle reports exactly one passed test, zero failures, and zero skips. It stops its capture server and shuts down the new simulator. It does not erase or modify existing simulator devices. If a prerequisite fails, it exits before reporting a pass and prints the relevant output location.

## Scope of evidence

This simulator run checks only synthetic unedited JPEG, HEIC, and MOV assets. It verifies the selected `.photo` resource for the two still images and `.video` for the movie, then compares the hashed staging file to the received PUT bytes. It does not exercise Nextcloud prepare/complete, nor does it prove the complete reconciliation behavior. A physical iPhone, edited photos, RAW+JPEG, Live Photos, and iCloud-optimized originals remain **not tested**; they must not be enabled for automatic skipping based on this simulator result.

Earlier PhotoKit results are historical until this script succeeds on the reconstructed worktree. The test XCTest itself is skipped during the ordinary suite unless the script supplies its capture URL and certificate pin.
