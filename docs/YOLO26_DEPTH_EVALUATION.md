# YOLO26 depth evaluation for SightBridge

## Decision (2026-11-10)

YOLO26 depth is a candidate for a *supplemental* distance cue, but the article
does not establish that it improves SightBridge's obstacle warnings on the
target phone and cameras. Do not add it to the deployed APK until the licensing,
calibration, latency, and walking-footage checks below are complete.

The LearnOpenCV article describes a single pass that returns object boxes and
depth. Ultralytics' depth task actually returns a dense depth map with **no
instance boxes or masks**. Object identification would still come from
SightBridge's EfficientDet-Lite2 classifier; its 80 COCO categories would not
expand by adding depth. A second model is needed for any new classes.

SightBridge currently runs EfficientDet-Lite2, ML Kit position cues, U2Netp
foreground regions, and a high-rate monocular expansion tracker. The tracker
estimates time to contact for a confirmed object, not meters. YOLO26n-depth
could add estimated per-object distance and an unnamed near-region cue, but
must not replace those existing checks or announce a path as clear.

## Integration design after the gates pass

1. Export the calibrated `yolo26n-depth` checkpoint to ONNX and pin its source,
   version, hash, output shape, preprocessing, and license in the repository.
   Keep all inference on-device through the existing ONNX Runtime dependency.
2. Run depth on a separate rate-limited worker so it cannot delay the camera,
   motion tracker, TalkBack/TTS, or MJPEG. Map output pixels back to the upright
   camera image and reject stale results after a source or rotation change.
3. Combine each *confirmed* detection box with a robust median of valid depth
   pixels from its central region. A box may contain background, so compare
   results with instance masks before using the value in speech. Ignore
   non-finite, zero, or unstable estimates.
4. Evaluate a lower-center near-field region for unnamed obstacles only after
   confirming that it is not ordinary floor, a camera occlusion, or a scene
   change. Require temporal agreement. Use cautious wording, and do not claim
   a precise distance or a safe route on the basis of one prediction.
5. Keep depth optional and report its availability in diagnostics. If the model
   is too slow, hot, or unreliable, disable only this cue and retain the current
   detection pipeline.

## Gates before an APK is installed

- **License:** The project owner chose AGPL-3.0 on 2026-11-10. The repository
  still has no top-level license declaration. Before applying AGPL to the app
  and bundling YOLO26 weights, review compatibility with the separately
  licensed Meta Wearables DAT SDK in the same APK. Meta's public SDK license
  refers to Developer Terms that require login to read. Also audit other
  bundled model and library notices, and make the exact corresponding source
  available with each distributed APK. Do not publish local DAT credentials or
  signing secrets.
- **Camera calibration:** Collect measured near-field distances from the exact
  phone and glasses camera setups. Ultralytics documents a camera/domain scale
  calibration step; published benchmark scores use scale alignment and do not
  establish raw error on either SightBridge camera.
- **Performance:** Measure end-to-end p50/p95 latency, memory, battery, and
  thermal behavior on the CPH2573 while EfficientDet, U2Netp, speech, and MJPEG
  are active. The published 272 ms CPU ONNX figure is inference-only on a
  32-core Xeon at 768 px, not an Android result.
- **Obstacle evidence:** Compare the present APK and depth candidate on the
  same labeled indoor/outdoor walking clips, including glass, shiny surfaces,
  low light, floor patterns, small obstacles, head turns, and camera shake.
  Record missed obstacles, false warnings per walking minute, and warning lead
  time. Perform supervised real-world trials before enabling speech alerts.

Sources:

- [LearnOpenCV article](https://learnopencv.com/yolo26-depth-estimation-metric-monocular-depth-and-what-you-can-build-with-it/)
- [Ultralytics depth task and calibration](https://docs.ultralytics.com/tasks/depth/)
- [Ultralytics licensing](https://www.ultralytics.com/license)
- [Meta Wearables DAT license notice](https://github.com/meta/meta-wearables-dat-android/blob/main/LICENSE)
