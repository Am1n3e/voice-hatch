# Third-party licenses and attributions

VoiceHatch uses the following components. The app bundle includes a copy of these notices under `Contents/Resources/Licenses/`. Model weights and the Ollama service are not bundled; they are obtained separately and remain subject to their own licenses.

## Bundled libraries

| Component | License | Upstream source |
| --- | --- | --- |
| FluidAudio 0.15.4 | [Apache 2.0](FluidAudio-LICENSE.txt) | [FluidAudio](https://github.com/FluidInference/FluidAudio/tree/b9d43724cbdb5a980e441fd54180964e94d470f7) |
| fastcluster (via FluidAudio) | [BSD license](fastcluster-LICENSE.md) | [FluidAudio's third-party notices](https://github.com/FluidInference/FluidAudio/tree/b9d43724cbdb5a980e441fd54180964e94d470f7/ThirdPartyLicenses) |
| VBx (via FluidAudio) | [Apache 2.0](vbx-LICENSE.md) | [FluidAudio's third-party notices](https://github.com/FluidInference/FluidAudio/tree/b9d43724cbdb5a980e441fd54180964e94d470f7/ThirdPartyLicenses) |
| Yams 6.0.2 | [MIT](Yams-LICENSE.txt) | [Yams](https://github.com/jpsim/Yams/tree/f4d4d6827d36092d151ad7f6fef1991c1b7192f6) |
| LibYAML (via Yams) | [MIT](LibYAML-LICENSE.txt) | [LibYAML](https://github.com/yaml/libyaml/blob/0.2.5/License) |

## Models and external inference

| Component | License | Upstream source |
| --- | --- | --- |
| NVIDIA Parakeet Realtime EOU 120M, 320 ms CoreML conversion | [NVIDIA Open Model License](Parakeet-NVIDIA-Open-Model-License.pdf) | [Original model](https://huggingface.co/nvidia/parakeet_realtime_eou_120m-v1) · [FluidInference CoreML conversion](https://huggingface.co/FluidInference/parakeet-realtime-eou-120m-coreml) |
| Qwen 2.5 3B Instruct (optional default `qwen2.5:3b`) | [Qwen Research License](Qwen2.5-3B-LICENSE.txt) | [Model card](https://huggingface.co/Qwen/Qwen2.5-3B-Instruct) · [Ollama package](https://ollama.com/library/qwen2.5:3b) |
| Ollama (optional, separate service) | [MIT](https://github.com/ollama/ollama/blob/main/LICENSE) | [Ollama](https://github.com/ollama/ollama) |

Licensed by NVIDIA Corporation under the NVIDIA Open Model License. The authoritative license is [published by NVIDIA](https://www.nvidia.com/en-us/agreements/enterprise-software/nvidia-open-model-license/).

Qwen is licensed under the Qwen RESEARCH LICENSE AGREEMENT, Copyright (c) Alibaba Cloud. All Rights Reserved. This license restricts the 3B model to non-commercial research or evaluation without a separate commercial license. VoiceHatch only stores the selected model's name in `config.yaml`; it does not redistribute its weights. Users can select other local models and should check the applicable terms. See the [model configuration examples](https://am1n3e.github.io/voice-hatch/docs/configuration/#local-model-options).

These components retain their own licenses. The [VoiceHatch source license](../LICENSE) is Apache 2.0 with the Commons Clause; a copy is included in new app builds as `VoiceHatch-LICENSE.txt`.
