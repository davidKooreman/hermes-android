# Ares Experimental On-Device Local Runtime — Third-Party Licences & Provenance

This optional Android ARM64 (`arm64-v8a`) experimental debug build (`com.hermesagent.ares.localdebug`)
packages an on-device Hermes Python runtime and embedded `llama.cpp` JNI inference library.
No GGUF model weights are bundled in the APK or repository; pinned model artifacts are downloaded
only after explicit user confirmation.

## Bundled Runtime Components

1. **Hermes Agent (local Android portability fork)**
   - Upstream base: `NousResearch/hermes-agent` commit `13bed071c448c7b2d63a89cc1db1eae2005aaf35`
   - Tested local fork branch/commit: `feat/ares-mobile-full` @ `dc723f2eb5654229d6c9c0cbd9a4ce9f709bfcc9`
     (embedded-phone browser OAuth/PKCE return and paste completion, full embedded mobile profile v2 +
     client-executed toolsets, with model-switch-pivot-aware
     persisted-turn receipts for both initial and later turns, atop `feat/ares-generation-speed` @
     `de9a4a4936e3b32d5c32757630347ad2d8db3359`, atop `mobile-runtime/android-portability` @
     `838c44a941ce2cbbfb93cb51265d9e40d0e4e585`; measured completed-response generation rates, the
     display-only live native counter bridge and connection-scoped `session.stats` on the standalone
     dashboard; the archive also ships Hermes's own MIT core locale catalogs `locales/<lang>.yaml`)
   - The archive additionally carries Ares's own `ares_phone` Hermes plugin under `ares_plugins/`
     (this repository's `hermes_plugins/ares_phone`, same licence as Ares), installed on the device at
     `$HERMES_HOME/plugins/ares_phone`.
   - Licence: MIT (`third_party/licenses/hermes-agent-MIT.txt`)
   - Note: Not yet published upstream; commit is the verified local portability fork, not upstream `main`.

2. **llama.cpp (embedded Android ARM64 CPU NEON JNI library `libares_llama.so`)**
   - Source: `https://github.com/ggml-org/llama.cpp` @ `1579b02545274244eb159d204218d8dfab37baf0`
   - Licence: MIT (`third_party/licenses/llama.cpp-MIT.txt`)
   - Vendored components: `ggml` (MIT), `nlohmann/json` (MIT), `cpp-httplib` (MIT),
     `sheredom/subprocess.h` (Unlicense), `xxhash` (BSD-2-Clause), `sha1`/`sha256` (Public Domain),
     `rotate-bits` (MIT).

3. **Chaquopy & Embedded CPython 3.14.8**
   - Chaquopy Gradle plugin `17.2.0`: MIT (`third_party/licenses/chaquopy-MIT.txt`)
   - Embedded CPython `3.14.8`: PSF-2.0 (`https://docs.python.org/3/license.html`)

4. **Cross-Compiled Android ARM64 Native Wheels**
   - `pydantic-core==2.50.1`: MIT
   - `jiter==0.17.0`: MIT
   - `psutil==8.0.0` (commit `380bd2b59c67b0e1b04bbf3a90b11744f4f96644`): BSD-3-Clause
   - `cffi==2.1.1`: MIT-0; statically linked `libffi==3.5.2`: MIT
   - `cryptography==50.0.2`: Apache-2.0 OR BSD-3-Clause; statically linked `OpenSSL==3.5.9`: Apache-2.0
   - `rpds-py==2026.9.1`: MIT
   - All six target Android API 24 `arm64-v8a` on CPython 3.14 (cryptography uses upstream `cp314-abi3`),
     are 16 KB aligned, and have no runtime dependency on Chaquopy's renamed OpenSSL libraries.

5. **Weak-Copyleft (`MPL-2.0`) Python Packages in Locked Mobile Closure**
   The locked wheel closure (`android/local-runtime/requirements-hermes-mobile-android-314.lock`)
   includes the following unmodified `MPL-2.0` packages from PyPI:
   - `certifi==2026.10.19` (MPL-2.0) — https://github.com/certifi/python-certifi
   - `pathspec==1.1.1` (MPL-2.0) — https://github.com/cpburnz/python-pathspec
   - `tqdm==4.70.1` (MPL-2.0 AND MIT) — https://github.com/tqdm/tqdm
   Zero GPL or AGPL packages are included (`pillow-heif` and broken `resvg-py` are explicitly excluded).

6. **Cloud Provider SDKs (full runtime)**
   - `anthropic==0.125.0` (MIT), `docstring-parser==0.18.0` (MIT)
   - `mistralai==2.10.1` (Apache-2.0), `eval-type-backport==0.4.0` (MIT), `jsonpath-python==1.1.6` (MIT),
     `opentelemetry-api==1.45.2` / `opentelemetry-semantic-conventions==0.66b2` (Apache-2.0)
   - `boto3==1.43.115` / `botocore==1.43.115` / `s3transfer==0.19.3` (Apache-2.0), `jmespath==1.1.0` (MIT)
   - `google-auth==2.62.0` (Apache-2.0), `pyasn1==0.6.5` / `pyasn1-modules==0.4.2` (BSD-2-Clause)
   - `azure-identity==1.26.0` / `azure-core==1.41.0` / `msal==1.39.0` / `msal-extensions==1.3.1` (MIT)
   - `pycparser==3.11` (BSD-3-Clause)
   - `python-dateutil==2.9.0.post0` (Apache-2.0 / BSD-3-Clause), `six==1.17.0` (MIT)

7. **`libhermes_python.so` python3 CLI launcher**
   - Ares source (`tools/local_runtime/python-launcher/hermes_python_launcher.c`), built with Android NDK
     28.2; it only `dlopen`s the bundled CPython above. Licence: same as Ares.

## User-Downloaded Model Weights (Not Bundled in APK)

- **Qwen3-0.6B-Q8_0.gguf**
  - Repository: `https://huggingface.co/Qwen/Qwen3-0.6B-GGUF`
  - Pinned revision: `23749fefcc72300e3a2ad315e1317431b06b590a`
  - Size: `639,446,688` bytes
  - SHA-256: `9465e63a22add5354d9bb4b99e90117043c7124007664907259bd16d043bb031`
  - Licence: Apache-2.0 (`third_party/licenses/Apache-2.0.txt`)
- **gemma-4-E2B-it-qat-UD-Q4_K_XL.gguf** (Google's QAT build of Gemma 4 E2B, 4-bit)
  - Repository: `https://huggingface.co/unsloth/gemma-4-E2B-it-qat-GGUF`
  - Pinned revision: `66a399f68ddd113b06dff02fca9523e55465d11d`
  - Size: `2,620,370,976` bytes
  - SHA-256: `e531007218dfab990486a5de7676a6932d6ea8dea233d1f698d7c21cf8a16889`
  - Licence: Apache-2.0 (`third_party/licenses/Apache-2.0.txt`)
- **mtp-gemma-4-E2B-it-Q4_0.gguf** (Gemma 4 assistant MTP head)
  - Repository: `https://huggingface.co/unsloth/gemma-4-E2B-it-qat-GGUF` (`MTP/` folder)
  - Pinned revision: `66a399f68ddd113b06dff02fca9523e55465d11d`
  - Size: `59,235,648` bytes
  - SHA-256: `586f2460b909008640981ec34060aa864e03c144fbabfb3173c4335087e4aae0`
  - Licence: Apache-2.0 (`third_party/licenses/Apache-2.0.txt`)
- **Qwen4-35B-A3B-Tarkh-Mobile-96E-Turbo-Q4Core-Q2-PV.gguf**
  - Repository: `https://huggingface.co/RTorney/Qwen4-35B-A3B-Tarkh-Mobile-GGUF`
  - Pinned revision: `862d684cd1fb8bce5a48425a6f4df164539a695e`
  - Size: `10,842,199,232` bytes
  - SHA-256: `ce2f417e7ca77ffd2042bb2b5da385d7d936d0ab7861dcd3637a2bdc5b821c5c`
  - Licence: Apache-2.0 (`third_party/licenses/Apache-2.0.txt`)
- **mtp-Qwen4-35B-A3B-Q4_K.gguf** (updated December 7 native two-token MTP companion, not Tarkh's DFlash2 `.pack`)
  - Repository: `https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF`
  - Pinned revision: `400b9113d44de8dfb8541a690aebbeaf8f597d3b`
  - Size: `1,578,429,920` bytes
  - SHA-256: `7f8c0bb48b83d2cb25bc97d1106c6d751a8be588ef8dd4a109b18b15e86e33aa`
  - Licence: Apache-2.0 (`third_party/licenses/Apache-2.0.txt`)
- **MiniCPM5-15B-A2.5B-Q4_K_M.gguf**
  - Repository: `https://huggingface.co/openbmb/MiniCPM5-15B-A2.5B-GGUF`
  - Pinned revision: `9f0e57b2c67d789c4d746ea10090653fa37886c9`
  - Size: `9,115,883,936` bytes
  - SHA-256: `658e7b698a9ad0a7bd061b9a676a48c5c6acc0cf8bb98e327d6b3c8b306cf523`
  - Licence: Apache-2.0 (`third_party/licenses/Apache-2.0.txt`)
- **MiniCPM5-15B-A2.5B-DSpark.gguf**
  - Repository: `https://huggingface.co/openbmb/MiniCPM5-15B-A2.5B-DSpark-GGUF`
  - Pinned revision: `fbb7871fae0a29ca526185497e6aafe15e024e99`
  - Size: `862,445,472` bytes
  - SHA-256: `13841d58795d722acfe260b30f8ef2bcd7dfa83709309287d399bb7ecd46df9e`
  - Licence: Apache-2.0 (`third_party/licenses/Apache-2.0.txt`)
- **Inkling-2-Mini-dondon-Q2_K_XXS.gguf**
  - Repository: `https://huggingface.co/kaitchup/Inkling-2-Mini-dondon-GGUF`
  - Pinned revision: `3979ca364825c630e076fffd7593e363960b4f3f`
  - Size: `6,482,438,688` bytes
  - SHA-256: `6544363539ea3ada86eab7ddb0f51e327c9104a32185b5b1b028551bdfbffe12`
  - Licence: Apache-2.0 (`third_party/licenses/Apache-2.0.txt`)
- **dspark-Inkling-2-Mini-Q8_0.gguf** (current mainline-layout DSpark)
  - Repository: `https://huggingface.co/unsloth/Inkling-2-Mini-GGUF`
  - Pinned revision: `8078d149286eec7193795413b9e0643da6d11fa1`
  - Size: `503,889,952` bytes
  - SHA-256: `3da00cf7c31bbe5662b3c0d373ecf782d74d32ef43990acc158ce60c2add72e0`
  - Licence: Apache-2.0 (`third_party/licenses/Apache-2.0.txt`)
