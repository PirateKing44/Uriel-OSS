# Third-party notices

This repository incorporates and modifies upstream open-source projects. Their original license files and copyright notices are retained within their imported source trees.

## AionUI

- Source: <https://github.com/iOfficeAI/AionUi>
- License: Apache License 2.0
- Imported path: `apps/aionui/`

## AionCore

- Source: <https://github.com/iOfficeAI/AionCore>
- License: Apache License 2.0
- Imported path: `services/aioncore/`

## FirstMate

- Source: <https://github.com/kunchenguid/firstmate>
- License: MIT
- Current use: architectural reference only

If FirstMate source is adapted later, the applicable MIT copyright and permission notice must be copied next to the adapted code or into this notice file before distribution.

## DeepSeek Harness

- Source: <https://github.com/deepseek-ai/deepseek-harness>
- Pinned commit: `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`
- License: MIT
- Current use: adapted code in the desktop client and backend. Each adapted file names its upstream path and commit in a header comment.

```text
MIT License

Copyright (c) 2026 DeepSeek

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## t3code

- Source: <https://github.com/pingdotgg/t3code>
- Pinned commit: `dc7270581800518b9d7d4db6c8e13852067c8c2d`
- License: MIT
- Current use: adapted code in the desktop client and backend. Each adapted file names its upstream path and commit in a header comment.

```text
MIT License

Copyright (c) 2026 T3 Tools Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Hermes Agent

- Source: <https://github.com/NousResearch/hermes-agent>
- Commit read: `77458ec9416` (the install on the Mac mini, 2026-11-19)
- License: MIT
- Current use: ported logic in `services/aioncore/crates/aionui-hermes/` (`media.rs`: the `MEDIA:` delivery-tag grammar from `apps/desktop/src/lib/chat-messages/parts.ts`; `notice.rs`: the no-reply markers from `gateway/response_filters.py` and the async-result parsing from `apps/desktop/src/lib/chat-messages/hydration.ts`); `activity.rs` (the `session.active_list` states from `gateway/session_active_list.py`); and in `apps/aionui/packages/desktop/src/renderer/` the reaction rules and picker (`pages/hermes/logic/eventReducer.ts`, `components/hermes/HermesTranscript/MessageToolbar.tsx`, from `apps/desktop/src/store/reactions.ts` and `apps/desktop/src/components/assistant-ui/thread/message-reactions.tsx`) and the reply pointer (`pages/hermes/logic/format.ts`, from `gateway/inbound_reply_context.py`). Each file names its sources in its header or next to the ported code.

```text
MIT License

Copyright (c) 2025 Nous Research

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Meta Astryx

- Source: <https://github.com/meta/astryx>
- Commit read: `04f0e4b7b571b855edb6940c4ae99cc71286cea9` (2026-11-23)
- License: MIT
- Current use: behaviour only, no code copied. The paste-as-chip rules in `apps/apple/Sources/CommandCenterCore/PastedText.swift` follow `packages/core/src/Chat/useChatPasteAsToken.ts` (a paste over 200 characters becomes a chip) and `pastedTextLabel.ts` (the "3 lines, 302 chars" label).

```text
MIT License

Copyright (c) 2026 Meta Platforms, Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
