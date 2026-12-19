import Foundation

/// HTML bodies ported from `browser_window/dialogs/about_dialog.py`.
@MainActor
enum AboutHTMLContent {
    private static let creditsTemplate = """
    <!DOCTYPE html>
    <html>
    <head>
    <meta charset="utf-8"/>
    <style>
    body { font-family: "Helvetica Neue", "Helvetica", "Arial", sans-serif; font-size: 13px; line-height: 1.45; color: __TEXT_COLOR__; background: __BG_COLOR__; }
    h2 { font-size: 15px; margin: 1em 0 0.4em 0; }
    h3 { font-size: 13px; margin: 1em 0 0.35em 0; }
    ul { margin: 0.2em 0 0.6em 1.2em; padding: 0; }
    li { margin: 0.2em 0; }
    p { margin: 0.4em 0; }
    a { color: __LINK_COLOR__; text-decoration: none; }
    .note { color: __NOTE_COLOR__; font-size: 12px; font-style: italic; margin-left: 1.2em; }
    </style>
    </head>
    <body>
    <h2>Author</h2>
    <p>Doug Nadel, and a myriad of AI zombies who wrote some code in exchange for brains.<br>
    <span style="font-size: 10px; color: __SUBNOTE_COLOR__;">I've said too much.</span><br>
    Contact: <a href="mailto:sillysotsoftware@yahoo.com">sillysotsoftware@yahoo.com</a>
    <br>GitHub: <a href="https://github.com/Waltz49/swiftie">Waltz49/swiftie</a>
    <br>Website: <a href="https://waltzremote.com">waltzremote.com</a>
    </p>
    <h3>License</h3>
    <p>Business Source License 1.1 (BSL 1.1)</p>
    <h3>Credits</h3>
    <p>Prowser is distributed under the Business Source License 1.1 (source-available; converts to MIT on the Change Date). See the License section for details.</p>
    <p>All intellectual property included in this work is owned by the original authors and contributors. If any work remains uncredited, it is an omission due to error.</p>
    <h2>Libraries &amp; frameworks</h2>
    <ul>
    <li><b>Swift</b> / <b>SwiftUI</b> / <b>AppKit</b> — <a href="https://developer.apple.com/swift/">developer.apple.com/swift</a></li>
    <li><b>ImageIO</b> (thumbnails, EXIF, image decode) — <a href="https://developer.apple.com/documentation/imageio">developer.apple.com/documentation/imageio</a></li>
    <li><b>Core Graphics</b> / <b>Core Image</b> (resize, filtering, display) — <a href="https://developer.apple.com/documentation/coregraphics">developer.apple.com/documentation/coregraphics</a></li>
    <li><b>Accelerate</b> (vector math, similarity, dlib BLAS/LAPACK) — <a href="https://developer.apple.com/documentation/accelerate">developer.apple.com/documentation/accelerate</a></li>
    <li><b>Vision</b> (on-device image feature prints) — <a href="https://developer.apple.com/documentation/vision">developer.apple.com/documentation/vision</a></li>
    <li><b>Core ML</b> (optional search model inference) — <a href="https://developer.apple.com/documentation/coreml">developer.apple.com/documentation/coreml</a></li>
    <li><b>Photos</b> (Apple Photos library browsing) — <a href="https://developer.apple.com/documentation/photokit">developer.apple.com/documentation/photokit</a></li>
    <li><b>AVFoundation</b> (speech synthesis) — <a href="https://developer.apple.com/documentation/avfoundation">developer.apple.com/documentation/avfoundation</a></li>
    <li><b>WebKit</b> (in-app help, license, and credits views) — <a href="https://developer.apple.com/documentation/webkit">developer.apple.com/documentation/webkit</a></li>
    <li><b>libwebp</b> (Google WebP codec, via <a href="https://github.com/SDWebImage/libwebp-Xcode">SDWebImage/libwebp-Xcode</a>) — <a href="https://developers.google.com/speed/webp">developers.google.com/speed/webp</a>
    (<a href="https://github.com/SDWebImage/libwebp-Xcode/blob/master/LICENSE">BSD 3-Clause License</a>)</li>
    <li><b>Swift-WebP</b> (Satoshi Namai) — <a href="https://github.com/ainame/Swift-WebP">GitHub: ainame/Swift-WebP</a>
    (<a href="https://github.com/ainame/Swift-WebP/blob/main/LICENSE">MIT License</a>)</li>
    <li><b>dlib</b> (native face detection and embeddings, when linked) — <a href="https://github.com/davisking/dlib">GitHub: davisking/dlib</a>
    (<a href="https://github.com/davisking/dlib/blob/master/dlib/LICENSE.txt">Boost Software License 1.0</a>)</li>
    </ul>
    <h2>Optional image generation (Python venv)</h2>
    <p class="note">Installed separately into the profile venv (Settings → Image Generation) from <code>requirements-imagegen.txt</code>; not bundled inside the macOS app binary.</p>
    <ul>
    <li><b>Python</b> — <a href="https://www.python.org/">python.org</a></li>
    <li><b>MFLUX</b> (Filip Strand; Apple Silicon diffusion inference) — <a href="https://github.com/mflux-community/mflux">GitHub: mflux-community/mflux</a> (MIT License), built on <b>MLX</b> — <a href="https://github.com/ml-explore/mlx">GitHub: ml-explore/mlx</a> (MIT License)</li>
    <li><b>PyTorch</b> &amp; <b>torchvision</b> — <a href="https://pytorch.org/">pytorch.org</a> (<a href="https://github.com/pytorch/pytorch/blob/main/LICENSE">BSD-3-Clause / PyTorch License</a>; <a href="https://github.com/pytorch/vision/blob/main/LICENSE">torchvision BSD 3-Clause License</a>)</li>
    <li><b>Hugging Face Diffusers</b> — <a href="https://github.com/huggingface/diffusers">GitHub: huggingface/diffusers</a> (Apache 2.0 License)</li>
    <li><b>Hugging Face Transformers</b> — <a href="https://github.com/huggingface/transformers">GitHub: huggingface/transformers</a> (Apache 2.0 License)</li>
    <li><b>Hugging Face Accelerate</b> — <a href="https://github.com/huggingface/accelerate">GitHub: huggingface/accelerate</a> (Apache 2.0 License)</li>
    <li><b>Hugging Face PEFT</b> (LoRA adapters) — <a href="https://github.com/huggingface/peft">GitHub: huggingface/peft</a> (Apache 2.0 License)</li>
    <li><b>Hugging Face Safetensors</b> — <a href="https://github.com/huggingface/safetensors">GitHub: huggingface/safetensors</a> (Apache 2.0 License)</li>
    <li><b>Hugging Face Hub</b> — <a href="https://github.com/huggingface/huggingface_hub">GitHub: huggingface/huggingface_hub</a> (Apache 2.0 License)</li>
    <li><b>SDNQ</b> (quantized diffusion pipelines) — <a href="https://github.com/Disty0/sdnq">GitHub: Disty0/sdnq</a> (GPL-3.0-only)</li>
    <li><b>Pillow</b> (PIL) — <a href="https://python-pillow.org/">python-pillow.org</a> (MIT-CMU License)</li>
    <li><b>piexif</b> — <a href="https://github.com/hMatoba/Piexif">GitHub: hMatoba/Piexif</a> (MIT License)</li>
    <li><b>certifi</b> — <a href="https://github.com/certifi/python-certifi">GitHub: certifi/python-certifi</a> (MPL 2.0 License)</li>
    </ul>
    <h2>Optional external tools &amp; services</h2>
    <ul>
    <li><b>LM Studio</b> (optional local LLM server for captioning and chat) — <a href="https://lmstudio.ai/">lmstudio.ai</a></li>
    <li><b>Hugging Face</b> (model and LoRA hosting) — <a href="https://huggingface.co/">huggingface.co</a></li>
    <li><b>Civitai</b> (optional LoRA origin lookup and downloads) — <a href="https://civitai.com/">civitai.com</a></li>
    </ul>
    <h2>Optional models (download)</h2>
    <p class="note">ResNet and CLIP Core ML packages may download on first use (Settings → Models for Search). dlib face weights may download on first use (Search for Known Person, cache faces, Settings → Face Recognition). License terms for search and face models are in the License window.</p>
    <h3>Search models (Core ML)</h3>
    <ul>
    <li><a href="https://huggingface.co/openai/clip-vit-base-patch32">openai/clip-vit-base-patch32</a> / <a href="https://huggingface.co/openai/clip-vit-large-patch14">openai/clip-vit-large-patch14</a> (CLIP, <a href="https://github.com/openai/CLIP/blob/main/LICENSE">MIT License</a>)</li>
    <li>PyTorch torchvision ResNet-18/50/101 ImageNet weights (<a href="https://github.com/pytorch/vision/blob/main/LICENSE">BSD 3-Clause License</a>)</li>
    </ul>
    <h3>Face recognition (dlib)</h3>
    <p>Detector and 128-D embedding weights (<code>shape_predictor_5_face_landmarks.dat</code>,
    <code>dlib_face_recognition_resnet_model_v1.dat</code>) are provided by the
    <a href="https://github.com/ageitgey/face_recognition_models">face_recognition_models</a> distribution
    (<a href="https://github.com/ageitgey/face_recognition_models/blob/master/LICENSE">CC0 1.0</a>).
    Credit: Davis King (dlib) and Adam Geitgey (face_recognition ecosystem).</p>
    <h3>Image generation models &amp; LoRAs (Hugging Face)</h3>
    <p class="note">Downloaded separately via Image → Manage models… or Help → Downloading AI Models. Each repository is subject to its own license on Hugging Face (gated models require accepting terms before download).</p>
    <ul>
    <li><b>Black Forest Labs (FLUX)</b> —
    <a href="https://huggingface.co/black-forest-labs/FLUX.1-schnell">FLUX.1-schnell</a>,
    <a href="https://huggingface.co/black-forest-labs/FLUX.1-dev">FLUX.1-dev</a>,
    <a href="https://huggingface.co/black-forest-labs/FLUX.1-Fill-dev">FLUX.1-Fill-dev</a>,
    <a href="https://huggingface.co/black-forest-labs/FLUX.2-klein-4B">FLUX.2-klein-4B</a>,
    <a href="https://huggingface.co/black-forest-labs/FLUX.2-klein-9B">FLUX.2-klein-9B</a>,
    <a href="https://huggingface.co/black-forest-labs/FLUX.2-klein-9b-kv">FLUX.2-klein-9b-kv</a></li>
    <li><b>SceneWorks</b> — <a href="https://huggingface.co/SceneWorks/flux2-klein-9b-kv-mlx">SceneWorks/flux2-klein-9b-kv-mlx</a></li>
    <li><b>Tongyi-MAI / Filip Strand</b> —
    <a href="https://huggingface.co/Tongyi-MAI/Z-Image-Turbo">Tongyi-MAI/Z-Image-Turbo</a>,
    <a href="https://huggingface.co/filipstrand/Z-Image-Turbo-mflux-4bit">filipstrand/Z-Image-Turbo-mflux-4bit</a></li>
    <li><b>Efficient-Large-Model (SANA)</b> — <a href="https://huggingface.co/Efficient-Large-Model/Sana_Sprint_0.6B_1024px_diffusers">Efficient-Large-Model/Sana_Sprint_0.6B_1024px_diffusers</a></li>
    <li><b>Stability AI</b> —
    <a href="https://huggingface.co/stabilityai/stable-diffusion-xl-base-1.0">stabilityai/stable-diffusion-xl-base-1.0</a>,
    <a href="https://huggingface.co/stabilityai/sd-vae-ft-mse">stabilityai/sd-vae-ft-mse</a></li>
    <li><b>Stable Diffusion 1.5 &amp; community checkpoints</b> —
    <a href="https://huggingface.co/stable-diffusion-v1-5/stable-diffusion-v1-5">stable-diffusion-v1-5/stable-diffusion-v1-5</a>,
    <a href="https://huggingface.co/SG161222/Realistic_Vision_V4.0_noVAE">SG161222/Realistic_Vision_V4.0_noVAE</a>,
    <a href="https://huggingface.co/SG161222/Realistic_Vision_V6.0_B1_noVAE">SG161222/Realistic_Vision_V6.0_B1_noVAE</a>,
    <a href="https://huggingface.co/stablediffusionapi/anythingfurry">stablediffusionapi/anythingfurry</a></li>
    <li><b>Optional LoRA presets</b> —
    <a href="https://huggingface.co/Shion1124/anime-character-lora_v1.5">Shion1124/anime-character-lora_v1.5</a>,
    <a href="https://huggingface.co/hank87/furrylora">hank87/furrylora</a></li>
    </ul>
    </body>
    </html>
    """

    private static let licenseTemplate = """
    <!DOCTYPE html>
    <html>
    <head>
    <meta charset="utf-8"/>
    <style>
    body { font-family: "Helvetica Neue", "Helvetica", "Arial", sans-serif; font-size: 13px; line-height: 1.45; color: __TEXT_COLOR__; background: __BG_COLOR__; }
    h1 { font-size: 16px; margin: 0 0 0.5em 0; }
    h2 { font-size: 14px; margin: 1em 0 0.35em 0; }
    p { margin: 0.4em 0; }
    .header { color: __NOTE_COLOR__; font-size: 12px; }
    table.params { width: 100%; border-collapse: collapse; margin: 0.4em 0 0.8em 0; }
    table.params th, table.params td { border: 1px solid __BORDER_COLOR__; padding: 6px 8px; vertical-align: top; text-align: left; }
    table.params th { background-color: __TABLE_HEADER_BG__; font-weight: bold; }
    table.params td.param { width: 28%; font-weight: bold; white-space: nowrap; }
    .terms p { margin: 0.65em 0; }
    .model-block { margin: 1em 0 1.2em 0; padding-top: 0.5em; border-top: 1px solid __BORDER_COLOR__; }
    .model-block h3 { font-size: 13px; margin: 0.6em 0 0.35em 0; }
    .license-text { font-size: 11px; line-height: 1.4; color: __NOTE_COLOR__; margin: 0.5em 0; }
    .license-text p { margin: 0.35em 0; }
    a { color: __LINK_COLOR__; text-decoration: none; }
    </style>
    </head>
    <body>
    <h1>Business Source License 1.1</h1>
    <p class="header">License text copyright &copy; 2026 Doug Nadel, All Rights Reserved.<br>
    &quot;Business Source License&quot; is a trademark of MariaDB plc.</p>
    <h2>Parameters</h2>
    <table class="params">
    <thead><tr><th>Parameter</th><th>Value</th></tr></thead>
    <tbody>
    <tr><td class="param">Licensor</td><td>Doug Nadel</td></tr>
    <tr><td class="param">Licensed Work</td><td>Prowser (Image Browser)<br>© 2026 Doug Nadel</td></tr>
    <tr><td class="param">Additional Use Grant</td><td>You may make production use of the Licensed Work for personal,
    non-commercial purposes, and for use within your organization
    (including affiliates under common control).</td></tr>
    <tr><td class="param">Change Date</td><td>Four years from the first public distribution of a specific
    version of the Licensed Work under this License.</td></tr>
    <tr><td class="param">Change License</td><td>MIT</td></tr>
    </tbody>
    </table>
    <h2>Notice</h2>
    <p>Business Source License 1.1</p>
    <h2>Terms</h2>
    <div class="terms">
    <p>The Licensor hereby grants you the right to copy, modify, create derivative
    works, redistribute, and make non-production use of the Licensed Work. The
    Licensor may make an Additional Use Grant, above, permitting limited
    production use.</p>
    <p>Effective on the Change Date, or the fourth anniversary of the first publicly
    available distribution of a specific version of the Licensed Work under this
    License, whichever comes first, the Licensor hereby grants you rights under
    the terms of the Change License, and the rights granted in the paragraph
    above terminate.</p>
    <p>If your use of the Licensed Work does not comply with the requirements
    currently in effect as described in this License, you must purchase a
    commercial license from the Licensor, its affiliated entities, or authorized
    resellers, or you must refrain from using the Licensed Work.</p>
    <p>All copies of the original and modified Licensed Work, and derivative works
    of the Licensed Work, are subject to this License. This License applies
    separately for each version of the Licensed Work and the Change Date may vary
    for each version of the Licensed Work released by Licensor.</p>
    <p>You must conspicuously display this License on each original or modified copy
    of the Licensed Work. If you receive the Licensed Work in original or
    modified form from a third party, the terms and conditions set forth in this
    License apply to your use of that work.</p>
    <p>Any use of the Licensed Work in violation of this License will automatically
    terminate your rights under this License for the current and all other
    versions of the Licensed Work.</p>
    <p>This License does not grant you any right in any trademark or logo of
    Licensor or its affiliates (provided that you may use a trademark or logo of
    Licensor as expressly required by this License).</p>
    <p>TO THE EXTENT PERMITTED BY APPLICABLE LAW, THE LICENSED WORK IS PROVIDED ON
    AN &quot;AS IS&quot; BASIS. LICENSOR HEREBY DISCLAIMS ALL WARRANTIES AND CONDITIONS,
    EXPRESS OR IMPLIED, INCLUDING (WITHOUT LIMITATION) WARRANTIES OF
    MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE, NON-INFRINGEMENT, AND
    TITLE.</p>
    </div>
    <h2>Third-party components (face recognition, optional models)</h2>
    <p>Face recognition and optional model downloads use third-party libraries and weights. Using them is subject to the licenses below, in addition to the Business Source License for Prowser itself.</p>
    <div class="model-block">
    <h3>dlib (face detection and embeddings)</h3>
    <p><b>Use:</b> The Swift build may statically link dlib (ProwserDlibBridge) when <code>Vendor/dlib-install</code> is built. The Python build may use dlib through the optional <code>face_recognition</code> package.</p>
    <p><b>Source:</b> <a href="https://github.com/davisking/dlib">github.com/davisking/dlib</a> —
    <a href="http://dlib.net/">dlib.net</a></p>
    <p><b>License:</b> <a href="https://github.com/davisking/dlib/blob/master/dlib/LICENSE.txt">Boost Software License 1.0</a></p>
    <div class="license-text">
    <p>Boost Software License - Version 1.0 - August 17th, 2003</p>
    <p>Permission is hereby granted, free of charge, to any person or organization obtaining a copy of the software and accompanying documentation covered by this license (the &quot;Software&quot;) to use, reproduce, display, distribute, execute, and transmit the Software, and to prepare derivative works of the Software, and to permit third-parties to whom the Software is furnished to do so, all subject to the following: The copyright notices in the Software and this entire statement, including the above license grant, this restriction and the following disclaimer, must be included in all copies of the Software, in whole or in part, and all derivative works of the Software, unless such copies or derivative works are solely in the form of machine-executable object code generated by a source language processor.</p>
    <p>THE SOFTWARE IS PROVIDED &quot;AS IS&quot;, WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE, TITLE AND NON-INFRINGEMENT. IN NO EVENT SHALL THE COPYRIGHT HOLDERS OR ANYONE DISTRIBUTING THE SOFTWARE BE LIABLE FOR ANY DAMAGES OR OTHER LIABILITY, WHETHER IN CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.</p>
    </div>
    </div>
    <div class="model-block">
    <h3>face_recognition (Python optional dependency)</h3>
    <p><b>Source:</b> <a href="https://github.com/ageitgey/face_recognition">github.com/ageitgey/face_recognition</a></p>
    <p><b>License:</b> <a href="https://github.com/ageitgey/face_recognition/blob/master/LICENSE">MIT License</a></p>
    <div class="license-text">
    <p>Copyright &copy; 2021, Adam Geitgey</p>
    <p>Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the &quot;Software&quot;), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:</p>
    <p>The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.</p>
    <p>THE SOFTWARE IS PROVIDED &quot;AS IS&quot;, WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.</p>
    </div>
    </div>
    <div class="model-block">
    <h3>dlib face recognition model weights</h3>
    <p><b>Models:</b> <code>shape_predictor_5_face_landmarks.dat</code>,
    <code>dlib_face_recognition_resnet_model_v1.dat</code></p>
    <p><b>Use:</b> Swift downloads <code>dlib_face_models.zip</code> on first use. Python installs the same files via <code>face_recognition_models</code>.</p>
    <p><b>Source:</b> <a href="https://github.com/ageitgey/face_recognition_models">github.com/ageitgey/face_recognition_models</a></p>
    <p><b>License:</b> <a href="https://creativecommons.org/publicdomain/zero/1.0/legalcode">CC0 1.0 Universal</a>
    (<a href="https://github.com/ageitgey/face_recognition_models/blob/master/LICENSE">deed on GitHub</a>)</p>
    <div class="license-text">
    <p>The person who associated a work with this deed has dedicated the work to the public domain by waiving all of his or her rights to the work worldwide under copyright law, including all related and neighboring rights, to the extent allowed by law. You can copy, modify, distribute and perform the work, even for commercial purposes, all without asking permission. Credit: Davis King (dlib) and Adam Geitgey (face_recognition ecosystem).</p>
    </div>
    </div>
    <h2>Optional downloadable search models (Core ML)</h2>
    <p>The Swift app may download optional Core ML packages for similar-image search (⌘K) and text search (⌘F). Those packages are converted from third-party weights. Using them is subject to the licenses below, in addition to the Business Source License for Prowser itself.</p>
    <div class="model-block">
    <h3>OpenAI CLIP (ViT-B/32 and ViT-L/14)</h3>
    <p><b>Models:</b> <a href="https://huggingface.co/openai/clip-vit-base-patch32">openai/clip-vit-base-patch32</a>,
    <a href="https://huggingface.co/openai/clip-vit-large-patch14">openai/clip-vit-large-patch14</a> (image tower, text tower, tokenizer vocabulary/merges).</p>
    <p><b>Source:</b> <a href="https://github.com/openai/CLIP">github.com/openai/CLIP</a></p>
    <p><b>License:</b> <a href="https://github.com/openai/CLIP/blob/main/LICENSE">MIT License</a> (full text at github.com/openai/CLIP)</p>
    <div class="license-text">
    <p>Copyright &copy; 2021 OpenAI</p>
    <p>Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the &quot;Software&quot;), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:</p>
    <p>The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.</p>
    <p>THE SOFTWARE IS PROVIDED &quot;AS IS&quot;, WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.</p>
    </div>
    </div>
    <div class="model-block">
    <h3>PyTorch torchvision ResNet (ImageNet-1K pretrained)</h3>
    <p><b>Models:</b> ResNet-18, ResNet-50, and ResNet-101 feature backbones (default ImageNet-1K weights), exported as Core ML feature extractors.</p>
    <p><b>Source:</b> <a href="https://github.com/pytorch/vision">github.com/pytorch/vision</a> —
    <a href="https://pytorch.org/vision/stable/models.html">pytorch.org/vision/stable/models.html</a></p>
    <p><b>License:</b> <a href="https://github.com/pytorch/vision/blob/main/LICENSE">BSD 3-Clause License</a> (torchvision; full text on GitHub)</p>
    <div class="license-text">
    <p>Copyright &copy; Soumith Chintala 2016, All rights reserved.</p>
    <p>Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met: Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution. Neither the name of the copyright holder nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.</p>
    <p>THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS &quot;AS IS&quot; AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.</p>
    <p>Pretrained ImageNet weights are subject to the terms under which they were trained and distributed via the torchvision model zoo.</p>
    </div>
    </div>
    </body>
    </html>
    """

    static func creditsHTML(settings: [String: Any]) -> String {
        themed(creditsTemplate, settings: settings)
    }

    static func licenseHTML(settings: [String: Any]) -> String {
        themed(licenseTemplate, settings: settings)
    }

    private static func themed(_ template: String, settings: [String: Any]) -> String {
        let uiTheme = (settings["ui_theme"] as? String ?? "dark").lowercased()
        let themeID = ThemeService.resolveThemeID(uiTheme, settings: settings)
        let merged = ThemeService.mergedColors(for: themeID, settings: settings)
        func hex(_ key: String, _ fallback: String) -> String {
            if let raw = merged[key] as? String, !raw.trimmingCharacters(in: .whitespaces).isEmpty {
                return raw.trimmingCharacters(in: .whitespaces)
            }
            return fallback
        }
        let dialogText = hex("dialog_text_color_hex", "#b6b6b6")
        let dialogBg = hex("dialog_background_hex", "#2a2a2a")
        let border = hex("default_border_color_hex", "#606060")
        let link = hex("current_image_border_color_hex", "#87ceeb")
        let note = ThemeBlendUtils.blendTextTowardBackground(
            textHex: dialogText,
            bgHex: dialogBg,
            blendPercent: 50
        )
        return template
            .replacingOccurrences(of: "__LINK_COLOR__", with: link)
            .replacingOccurrences(of: "__NOTE_COLOR__", with: note)
            .replacingOccurrences(of: "__SUBNOTE_COLOR__", with: note)
            .replacingOccurrences(of: "__BORDER_COLOR__", with: border)
            .replacingOccurrences(of: "__TABLE_HEADER_BG__", with: dialogBg)
            .replacingOccurrences(of: "__TEXT_COLOR__", with: dialogText)
            .replacingOccurrences(of: "__BG_COLOR__", with: dialogBg)
    }
}
