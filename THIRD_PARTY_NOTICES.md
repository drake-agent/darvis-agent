# Third-party notices

## Local OCR runtime

The screen-reading build includes Tesseract 5 (the exact version is in `manifest.json`, below) and its English model for local numeric/code cross-checks.
Source: https://github.com/tesseract-ocr/tesseract and https://github.com/tesseract-ocr/tessdata_fast .
Tesseract uses the Apache License 2.0. The runtime, dependencies, versions and source hashes are listed in `Contents/Resources/OCR/manifest.json`.
Unmodified license notices for Tesseract, Leptonica and its bundled image/compression dependencies are in `Contents/Resources/OCR/licenses/`.
The packaging step changes dynamic-library lookup paths and signs the copied binaries. It does not change OCR code or model weights.

## SpeexDSP (call window echo canceller)

Source: https://github.com/xiph/speexdsp, tag SpeexDSP-1.2.1 (tarball SHA-256
`d17ca363654556a4ff1d02cc13d9eb1fc5a8642c90b40bd54ce266c3807b91a7`). Vendored in `src/Sources/SpeexDSP`: the echo canceller
`mdf.c`, the preprocessor `preprocess.c` (residual echo suppression) and their FFT/filterbank files, unmodified; only the
configure-generated `speexdsp_config_types.h` was written (see `UPSTREAM`). License: BSD-3-Clause:

```
Copyright 2002-2008 	Xiph.org Foundation
Copyright 2002-2008 	Jean-Marc Valin
Copyright 2005-2007	Analog Devices Inc.
Copyright 2005-2008	Commonwealth Scientific and Industrial Research
                        Organisation (CSIRO)
Copyright 1993, 2002, 2006 David Rowe
Copyright 2003 		EpicGames
Copyright 1992-1994	Jutta Degener, Carsten Bormann

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:

- Redistributions of source code must retain the above copyright
notice, this list of conditions and the following disclaimer.

- Redistributions in binary form must reproduce the above copyright
notice, this list of conditions and the following disclaimer in the
documentation and/or other materials provided with the distribution.

- Neither the name of the Xiph.org Foundation nor the names of its
contributors may be used to endorse or promote products derived from
this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
``AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL THE FOUNDATION OR
CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

The FFT files (`kiss_fft.c`, `kiss_fftr.c`, `kiss_fft.h`, `kiss_fftr.h`, `_kiss_fft_guts.h`) are kiss_fft as shipped in
SpeexDSP, under its own BSD-3-Clause licence:

```
Copyright (c) 2003-2004, Mark Borgerding
Copyright (c) 2005-2007, Jean-Marc Valin

All rights reserved.

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

    * Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.
    * Neither the author nor the names of any contributors may be used to endorse or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```


## Sparkle (Mac app auto-update)

Source: https://github.com/sparkle-project/Sparkle, release 2.10.1, the Swift Package Manager binary
(`Sparkle.xcframework`), unmodified, shipped as `Contents/Frameworks/Sparkle.framework`. License: MIT, Copyright (c)
2006-2013 Andy Matuschak, Elgato Systems GmbH, Kornel Lesiński and the Sparkle contributors (full text in the
repository `LICENSE`).
