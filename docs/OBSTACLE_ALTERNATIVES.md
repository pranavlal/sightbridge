# Lower-friction obstacle-cue candidates

Review date: 2026-11-10. SightBridge now bundles the Depth Anything V2 Small
metric indoor model to estimate distance for confirmed regions. The other rows
remain research candidates. None is evidence that a route is safe. SightBridge uses EfficientDet-Lite2 for
COCO labels, ML Kit for unnamed boxes, U2Netp for salient regions, and monocular
expansion tracking inside a confirmed object box. It has no scene-wide
motion/parallax cue.

| Candidate | New information | License and Android fit | Main limitation |
| --- | --- | --- | --- |
| MiDaS v2.1 Small LiteRT, 256 px | Relative inverse-depth map for all pixels | [MIT model card](https://huggingface.co/litert-community/MiDaS-small); ~33 MB TFLite, with an Android LiteRT sample | No meters or object names; needs target-phone latency and walking-scene evaluation |
| Depth Anything V2 Small metric (Hypersim indoor or VKITTI outdoor) | Estimated meters per pixel | [Apache-2.0 weights](https://huggingface.co/depth-anything/Depth-Anything-V2-Metric-Hypersim-Small); 24.8M parameters; ONNX/Android community ports exist | Separate indoor/outdoor models trained on synthetic domains; substantial memory and compute, scale error must be measured on the actual cameras |
| Scene-wide motion expansion/parallax | Looming or close-looking regions without an object box | Original image-processing code; no model-weight license | Head turns, camera shake and textureless/glass surfaces can mimic or hide obstacles; cannot name them or provide metric distance |
| ARCore Depth API, phone camera only | Motion-based depth map, optionally aided by a supported sensor | [Google Depth API](https://developers.google.com/ar/develop/java/depth/developer-guide); OnePlus 12 is listed as supporting it | No glasses/USB camera support; integration requires an ARCore camera session and Camera2 sharing work, while SightBridge currently uses CameraX |

## Recommended sequence

1. Prototype MiDaS Small **offline** on recorded frames from the intended
   cameras. Compare whether near/far ordering helps identify obstacles that
   EfficientDet and U2Netp miss, including floor, curbs, glass, shadows, and
   head turns. Use within-frame ordering and temporal consistency; relative
   output does not support a fixed distance threshold in meters.
2. Benchmark the same model on the CPH2573 with EfficientDet, U2Netp, speech,
   and MJPEG active. Keep depth processing separate from the fast camera/motion
   path and reject stale results after camera or rotation changes.
3. If relative depth is useful but numeric distances are required, compare the
   Apache-2.0 Depth Anything V2 Small *metric* indoor/outdoor checkpoints on
   measured camera images. Do not treat their synthetic-domain meter output as
   validated without checking scale and near-field error.
4. Extend motion tracking beyond confirmed object boxes only after testing it
   on stationary backgrounds, camera turns and typical walking motion. Fuse
   cues with confirmed detections rather than replacing existing warnings.
5. For identification of new obstacle classes, collect labeled examples from
   the intended camera viewpoint and fine-tune a permissively licensed small
   detector. A depth-only model cannot add class names. The existing
   [ground-hazard research](GROUND_HAZARD_RESEARCH.md) has not yet reached
   deployable accuracy.

An APK with new spoken obstacle warnings should follow paired baseline/candidate
tests on representative walking sequences: misses, false alerts per minute,
warning lead time, latency, and thermal behavior. Until then, the current phone
APK remains the tested reference.
