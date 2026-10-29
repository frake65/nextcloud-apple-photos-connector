#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
IOS_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
REPO_ROOT="$(cd "$IOS_ROOT/.." && pwd)"
PHOTO_TYPE="${1:-}"
case "$PHOTO_TYPE" in
    jpeg|heic|mov) ;;
    *) echo "Usage: $0 jpeg|heic|mov" >&2; exit 2 ;;
esac
OUT="$REPO_ROOT/.build/recovery-20261028/photo-kit/run-$(date +%Y%m%d%H%M%S)-$PHOTO_TYPE-$$"
FIXTURES="$OUT/fixtures"
CAPTURE="$OUT/capture"
mkdir -p "$FIXTURES" "$CAPTURE"

for tool in xcodebuild xcrun openssl python3 swift sips; do
    command -v "$tool" >/dev/null || { echo "Missing required tool: $tool" >&2; exit 2; }
done

RUNTIME="com.apple.CoreSimulator.SimRuntime.iOS-27-0"
DEVICE_TYPE="com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max"
xcrun simctl list runtimes | grep -q "$RUNTIME" || { echo "Required iOS 27 simulator runtime is unavailable." >&2; exit 2; }

cat > "$OUT/make-mov.swift" <<'SWIFT'
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Darwin

let output = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.removeItem(at: output)
let writer = try AVAssetWriter(outputURL: output, fileType: .mov)
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264,
    AVVideoWidthKey: 64,
    AVVideoHeightKey: 64
])
input.expectsMediaDataInRealTime = false
let attributes: [String: Any] = [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
    kCVPixelBufferWidthKey as String: 64,
    kCVPixelBufferHeightKey as String: 64,
    kCVPixelBufferCGImageCompatibilityKey as String: true,
    kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
]
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)
guard writer.canAdd(input) else { fatalError("AVAssetWriterInput unavailable") }
writer.add(input)
guard writer.startWriting() else { fatalError(writer.error?.localizedDescription ?? "startWriting failed") }
writer.startSession(atSourceTime: .zero)
for frame in 0..<6 {
    while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.01) }
    var buffer: CVPixelBuffer?
    guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, adaptor.pixelBufferPool!, &buffer) == kCVReturnSuccess,
          let pixelBuffer = buffer else { fatalError("pixel buffer allocation failed") }
    CVPixelBufferLockBaseAddress(pixelBuffer, [])
    if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
        memset(base, Int32(frame * 30), CVPixelBufferGetBytesPerRow(pixelBuffer) * 64)
    }
    CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
    guard adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 2)) else {
        fatalError(writer.error?.localizedDescription ?? "append failed")
    }
}
input.markAsFinished()
let semaphore = DispatchSemaphore(value: 0)
writer.finishWriting { semaphore.signal() }
semaphore.wait()
guard writer.status == .completed else { fatalError(writer.error?.localizedDescription ?? "MOV creation failed") }
SWIFT

cat > "$OUT/make-image.swift" <<'SWIFT'
import AppKit
import Foundation

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
for y in 0..<64 {
    for x in 0..<64 {
        bitmap.setColor(NSColor(calibratedRed: CGFloat(x) / 63, green: CGFloat(y) / 63, blue: 0.35, alpha: 1), atX: x, y: y)
    }
}
let encoded = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.82])!
try encoded.write(to: output, options: .atomic)
SWIFT
case "$PHOTO_TYPE" in
    jpeg)
        swift "$OUT/make-image.swift" "$FIXTURES/APC_PhotoKit_JPEG.jpg"
        FIXTURE_PATH="$FIXTURES/APC_PhotoKit_JPEG.jpg"
        FIXTURE_NAME="APC_PhotoKit_JPEG.jpg"
        ;;
    heic)
        swift "$OUT/make-image.swift" "$FIXTURES/intermediate.jpg"
        sips -s format heic "$FIXTURES/intermediate.jpg" --out "$FIXTURES/APC_PhotoKit_HEIC.heic" >/dev/null
        FIXTURE_PATH="$FIXTURES/APC_PhotoKit_HEIC.heic"
        FIXTURE_NAME="APC_PhotoKit_HEIC.heic"
        ;;
    mov)
        swift "$OUT/make-mov.swift" "$FIXTURES/APC_PhotoKit_MOV.mov"
        FIXTURE_PATH="$FIXTURES/APC_PhotoKit_MOV.mov"
        FIXTURE_NAME="APC_PhotoKit_MOV.mov"
        ;;
esac

openssl req -x509 -newkey rsa:2048 -nodes -days 2 -keyout "$OUT/capture-key.pem" -out "$OUT/capture-cert.pem" \
    -subj "/CN=127.0.0.1" -addext "subjectAltName=IP:127.0.0.1,DNS:localhost" \
    -addext "basicConstraints=critical,CA:TRUE" >/dev/null 2>&1
CERT_SHA256="$(python3 - "$OUT/capture-cert.pem" <<'PY'
import hashlib, ssl, sys
der = ssl.PEM_cert_to_DER_cert(open(sys.argv[1], encoding="ascii").read())
print(hashlib.sha256(der).hexdigest())
PY
)"

DEVICE_ID="$(xcrun simctl create "APC PhotoKit Verification $(date +%Y%m%d%H%M%S)" "$DEVICE_TYPE" "$RUNTIME")"
SERVER_PID=""
cleanup() {
    if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2>/dev/null || true; wait "$SERVER_PID" 2>/dev/null || true; fi
    xcrun simctl shutdown "$DEVICE_ID" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

xcrun simctl boot "$DEVICE_ID"
xcrun simctl bootstatus "$DEVICE_ID" -b >/dev/null
xcrun simctl keychain "$DEVICE_ID" add-root-cert "$OUT/capture-cert.pem"
xcrun simctl addmedia "$DEVICE_ID" "$FIXTURE_PATH"

xcodebuild build-for-testing -project "$IOS_ROOT/ApplePhotosConnector.xcodeproj" -scheme ApplePhotosConnectorTests \
    -destination "platform=iOS Simulator,id=$DEVICE_ID" \
    -derivedDataPath "$OUT/DerivedData" -clonedSourcePackagesDirPath "$OUT/SourcePackages" > "$OUT/build-for-testing.log" 2>&1 || {
        echo "Build-for-testing failed. Read $OUT/build-for-testing.log" >&2
        exit 4
    }
xcrun simctl install "$DEVICE_ID" "$OUT/DerivedData/Build/Products/Debug-iphonesimulator/ApplePhotosConnector.app"

python3 "$SCRIPT_DIR/photo_payload_capture_server.py" "$OUT/capture-cert.pem" "$OUT/capture-key.pem" "$CAPTURE" "$OUT/capture-port" > "$OUT/capture-server.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 100); do
    [ -s "$OUT/capture-port" ] && break
    kill -0 "$SERVER_PID" 2>/dev/null || { echo "Capture server failed; see $OUT/capture-server.log" >&2; exit 3; }
    sleep 0.1
done
[ -s "$OUT/capture-port" ] || { echo "Capture server did not start; see $OUT/capture-server.log" >&2; exit 3; }
PORT="$(cat "$OUT/capture-port")"

# The app bundle ID is registered by the host-app test. Grant only Photos access on this new synthetic simulator.
xcrun simctl privacy "$DEVICE_ID" grant photos de.kettenbeil.photosconnector
xcrun simctl spawn "$DEVICE_ID" launchctl setenv APC_CAPTURE_URL "https://127.0.0.1:$PORT"
xcrun simctl spawn "$DEVICE_ID" launchctl setenv APC_CAPTURE_CERT_SHA256 "$CERT_SHA256"
xcrun simctl spawn "$DEVICE_ID" launchctl setenv APC_PHOTOKIT_FIXTURE "$FIXTURE_NAME"

xcodebuild test-without-building -project "$IOS_ROOT/ApplePhotosConnector.xcodeproj" -scheme ApplePhotosConnectorTests \
    -destination "platform=iOS Simulator,id=$DEVICE_ID" \
    -derivedDataPath "$OUT/DerivedData" -clonedSourcePackagesDirPath "$OUT/SourcePackages" \
    -only-testing:ApplePhotosConnectorTests/PhotoKitPayloadVerificationTests/testProgressOverloadDispatchesExactlyOnce \
    -only-testing:ApplePhotosConnectorTests/PhotoKitPayloadVerificationTests/testPhotoKitProductionExportHashMatchesReceivedWebDAVPut \
    -resultBundlePath "$OUT/PhotoKitPayloadVerification.xcresult" > "$OUT/xcodebuild.log" 2>&1 || {
        echo "PhotoKit verification failed. Read $OUT/xcodebuild.log and $OUT/PhotoKitPayloadVerification.xcresult" >&2
        exit 4
    }
xcrun xcresulttool get test-results summary --path "$OUT/PhotoKitPayloadVerification.xcresult" > "$OUT/summary.json"
python3 - "$OUT/summary.json" <<'PY'
import json, sys
summary = json.load(open(sys.argv[1], encoding="utf-8"))
if summary.get("totalTestCount") != 2 or summary.get("passedTests") != 2 or summary.get("failedTests") != 0 or summary.get("skippedTests") != 0:
    print("PhotoKit test did not execute and pass; inspect summary.json and xcodebuild.log", file=sys.stderr)
    sys.exit(1)
PY

grep -q 'APC_PHOTOKIT_TEST stage=webdav-put-transport' "$OUT/xcodebuild.log"
grep -q 'APC_PHOTOKIT_TEST stage=put-complete' "$OUT/xcodebuild.log"
python3 - "$CAPTURE" <<'PY'
import glob, hashlib, json, os, re, sys
captures = sys.argv[1]
receipts = glob.glob(os.path.join(captures, "received-*.bin.json"))
if len(receipts) != 1:
    raise SystemExit(f"Expected exactly one completed capture receipt, found {len(receipts)}")
receipt_path = receipts[0]
payload_path = receipt_path[:-5]
receipt = json.load(open(receipt_path, encoding="utf-8"))
if receipt.get("bytes", 0) <= 0 or not re.fullmatch(r"[0-9a-f]{64}", receipt.get("sha256", "")):
    raise SystemExit("Capture receipt is missing a positive byte count or SHA-256")
digest = hashlib.sha256()
with open(payload_path, "rb") as payload:
    for block in iter(lambda: payload.read(1024 * 1024), b""):
        digest.update(block)
if os.path.getsize(payload_path) != receipt["bytes"] or digest.hexdigest() != receipt["sha256"]:
    raise SystemExit("Captured PUT bytes do not match the capture server receipt")
print(f"Capture PUT verified: {receipt['bytes']} bytes; SHA-256 receipt valid")
PY

echo "PASS: synthetic $PHOTO_TYPE PhotoKit export → staged SHA-256 → received WebDAV PUT"
echo "Results: $OUT/PhotoKitPayloadVerification.xcresult"
echo "Xcode log: $OUT/xcodebuild.log"
echo "Captured synthetic payload and receipt: $CAPTURE"
