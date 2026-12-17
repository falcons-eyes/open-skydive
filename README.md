# open-skydive

말 한마디로 내 Mac을 조작하는 **로컬 LLM 컴퓨터 사용 에이전트**입니다.
OpenAI가 소개한 실시간 computer use(Skydive)를 보고 그 속도가 어디서 나오는지 추론해
직접 만들어 본 오픈소스 구현입니다. 화면을 계속 지켜보면서 말이 끝나기 전에 준비를 시작합니다.
명령은 따로 끊지 않고 하나로 이어지는 세션에서 처리합니다. 모델은 내 서버에서 돌립니다.

> An open-source, local-LLM computer-use agent for macOS, inspired by OpenAI's real-time
> "Skydive" demo. A Swift host reads the screen (Accessibility tree + screen stream) and acts with
> real clicks and keystrokes; a Rust core streams actions from any OpenAI/Anthropic-compatible
> server (e.g. vLLM) and runs each one as soon as it is parsed. One persistent, append-only
> session keeps the server's prefix cache warm, so follow-up steps start in ~0.2 s.
> Not affiliated with OpenAI.

> ⚠️ 실험 단계의 PoC입니다. 이 앱은 손쉬운 사용·화면 기록 권한으로 실제 마우스와 키보드를
> 움직입니다. 중요한 계정이 로그인된 환경에서는 동작을 지켜보면서 쓰세요.
> [안전장치](#안전장치와-한계)도 함께 읽어 주세요.

## 무엇을 하나요

- **화면 아래의 작은 바**: 앱은 Dock 아이콘 없이 떠 있고 화면 아래 가운데에 유리 질감의 바
  하나만 보입니다. 대기, 듣는 중, 작업 중, 확인 요청, 펼침, 완료·일시정지·오류가 이 바 하나에서
  바뀝니다. 바는 포커스를 가져가지 않으므로 에이전트가 조작하는 앱이 계속 앞에 있습니다.
  macOS 26 이상에서는 Liquid Glass로, 그 아래 버전에서는 반투명 재질로 그립니다.
- **말로 명령하기**: ⌥Space를 누르고 "크롬에서 뉴스 눌러줘"처럼 말하면 됩니다. 음성 인식은
  기기에서 바로 처리하고(ko-KR), 글자로 입력해도 됩니다.
- **끊기지 않는 세션**: "뒤로 가줘", "아까 그거 다시"처럼 앞 명령에 이어서 말하면 맥락을
  이해합니다. 매 요청이 "직전 요청 + 새 이벤트" 형태라서 서버의 프리픽스 캐시가 거의 전부
  재사용됩니다. 실측으로 처음 화면을 읽을 때는 2.0초, 이어지는 단계는 0.1–0.3초였어요.
- **말이 끝나기 전에 준비**: 말을 시작하는 순간 화면을 읽고 서버 캐시를 데워 둡니다.
- **화면을 계속 지켜보기**: 접근성 트리로 화면 요소를 읽고 화면 기록 권한이 있으면 변화를
  스트림으로 감지합니다. 바뀐 영역만 다시 보내고 화면이 멈춘 걸 확인한 뒤 다음 동작을 합니다.
- **파이프라인 실행**: 모델이 동작을 한 줄 쓰는 즉시 실행합니다. 응답이 끝나기를 기다리지
  않습니다.
- **에이전트 전용 커서**: 에이전트는 보라색 커서를 따로 씁니다. 일반 앱의 클릭과 스크롤은 그
  앱에만 이벤트를 보내므로 내 마우스 커서는 움직이지 않습니다. 작업 중에도 마우스를 자유롭게
  옮길 수 있습니다.
- **사용자가 손대면 멈춤**: 작업 중에 클릭하거나 스크롤하거나 키보드를 쓰면 바로
  일시정지합니다. 마우스를 옮기기만 해서는 멈추지 않습니다. 세션은 그대로 유지됩니다.
- **바 안에서 확인**: 되돌릴 수 없어 보이는 동작은 바가 그 자리에서 묻습니다. 기본 버튼은
  **거부**이고 **허용**은 바가 나타난 뒤 잠깐(0.6초) 지나야 눌립니다. 바가 뜨는 순간 이미 가던
  클릭이 허용으로 들어가는 일을 막기 위해서입니다. 확인 줄에는 실제로 실행될 내용(누를 요소의
  id와 역할, 또는 입력할 글자 그대로)이 앱 쪽에서 만든 문구로 나옵니다. 화면 속 라벨은 이 줄에
  들어가지 않습니다.
- **메뉴 막대와 설정**: 메뉴 막대의 반짝이 아이콘에서 상태 확인, 새 대화, 활동 로그, 설정, 바
  숨기기를 합니다. 설정 창에서 아래 표의 값을 고칠 수 있습니다.
- **안전장치**: 터미널, 키체인, 비밀번호 관리자, 시스템 설정은 아예 보지도 건드리지도
  않습니다. 화면 속 글자는 데이터로만 다룹니다.
- **웹 페이지 지원**: Chrome 계열 브라우저의 페이지 내용을 읽고 링크는 실제 마우스 클릭으로
  누릅니다. Chrome은 앱 전용 클릭 이벤트를 받지 않기 때문입니다. 커서는 클릭 순간에만 그 자리에
  갔다가 곧바로 원래 위치로 돌아옵니다. 누르기 직전에 그 위치에 정말 그 요소가 있는지 확인합니다.

## 구조

```
┌──────────────── macOS ────────────────┐   NDJSON    ┌──────────── Rust core ────────────┐   HTTP/SSE   ┌──────── LLM 서버 ────────┐
│ Open Skydive.app (바, 음성)            │ ◀─────────▶ │ skydive-agent                     │ ───────────▶ │ OpenAI / Anthropic 호환   │
│  · 접근성 트리 읽기, 화면 스트림       │   stdio     │  · 영속 타임라인(라이브 모드)      │              │ (예: vLLM + qwen4-35b-a3b)│
│  · 클릭·키 입력(AXPress/앱 전용 이벤트)│             │  · 스트리밍 파서 → 즉시 실행       │              └───────────────────────────┘
│  · 바 안의 확인, 사용자 개입 감지      │             │  · 안전 게이트, 루프 감지, 압축    │
└───────────────────────────────────────┘             └───────────────────────────────────┘
```

| 경로 | 내용 |
|---|---|
| `mac/` | Swift 패키지: `SkydiveKit`(프로토콜·세션), `SkydiveMac`(접근성·CGEvent·ScreenCaptureKit), `skydive` CLI, `SkydiveApp` 떠 있는 바·메뉴 막대·설정 창 |
| `core/` | Rust 워크스페이스: `skydive-core`, `skydive-agent`, `mock-llm`(테스트용 가짜 서버) |
| `scripts/` | `e2e.sh`(LLM 없이 전체 테스트), `build-app.sh`(앱 빌드·서명), `run-local-llm.sh` |
| `docs/` | [LIVE.md](docs/LIVE.md)(라이브 모드 설계·측정), [PROTOCOL.md](docs/PROTOCOL.md), [ARCHITECTURE.md](docs/ARCHITECTURE.md), [RESEARCH.md](docs/RESEARCH.md) |

## 필요한 것

- macOS 13 이상 (Apple Silicon 권장), Xcode 또는 Swift 5.9+ 도구
- Rust (stable, `cargo`)
- OpenAI 또는 Anthropic 호환 API를 제공하는 LLM 서버. 개발에는 vLLM으로 띄운
  `qwen4-35b-a3b`를 썼습니다. 서버 없이도 아래 체험은 할 수 있습니다.

## 1분 체험 (LLM 서버 없이)

가짜 LLM 서버(`mock-llm`)와 가상 데스크톱으로 전체 흐름을 돌려 봅니다.
네트워크도, API 키도, 권한도 필요 없습니다.

```bash
git clone https://github.com/falcons-eyes/open-skydive.git
cd open-skydive
bash scripts/e2e.sh
```

## 설치

```bash
bash scripts/build-app.sh --install     # Rust 코어 + 앱을 빌드해서 ~/Applications 에 설치
open ~/Applications/"Open Skydive.app"
```

키체인에 "Apple Development" 서명 인증서가 있으면 그걸로 서명합니다. 그러면 다시 빌드해도
macOS 권한이 유지됩니다. 인증서가 없으면 임시(ad-hoc) 서명을 하므로 빌드할 때마다 권한을 다시
줘야 합니다. 앱은 hardened runtime으로 서명됩니다.

## 셋업

### 1. LLM 서버 연결

API 키를 키체인에 한 번 저장합니다(입력 프롬프트가 뜹니다).

```bash
security add-generic-password -s open-skydive -a llm-api-key -w
```

앱은 셸 환경변수를 읽지 않습니다. Finder에서 실행한 앱은 환경변수를 받지 못하고 다른
프로세스가 환경변수를 심어 앱 권한을 빌려 쓰는 것도 막기 위해서입니다. 설정은 앱의 defaults에
적습니다.

```bash
D=dev.falconeyes.openskydive
defaults write $D LLMBaseURL "http://127.0.0.1:30590/v1"   # 서버 주소
defaults write $D LLMModel   "qwen4-35b-a3b"               # 모델 이름
defaults write $D LLMAPI     "openai"                      # openai | anthropic
defaults write $D ReasoningEffort "low"                    # none | low | high (low 권장)
```

API 키를 평문 HTTP로 다른 컴퓨터에 보내지는 않습니다. 원격 서버라면 `https://`를 쓰거나 아래
SSH 터널을 쓰세요.

### 2. (선택) SSH 터널

LLM 서버가 SSH로만 닿는다면 앱이 필요할 때 터널을 엽니다. 두 값이 모두 있어야 동작합니다.
로컬 쪽 주소는 `127.0.0.1`만 허용합니다.

```bash
defaults write $D SSHHost    "my-gpu-box"                          # ~/.ssh/config 의 호스트 이름
defaults write $D SSHForward "127.0.0.1:30590:127.0.0.1:8000"      # 로컬포트:원격호스트:원격포트
```

### 3. macOS 권한

처음 실행하면 macOS가 차례로 권한을 묻습니다.

| 권한 | 용도 | 필수 |
|---|---|---|
| 손쉬운 사용 | 화면 요소 읽기, 클릭·키 입력 | 예 |
| 마이크, 음성 인식 | 음성 명령 | 음성을 쓸 때 |
| 화면 기록 | 화면 변화 감지(스트림). 메뉴 막대의 **Enable screen watching**으로 켭니다 | 아니요(없으면 접근성 트리를 반복해서 읽습니다) |

메뉴 막대 아이콘을 열면 `Accessibility: ok`, `LLM: 127.0.0.1:30590 · API key: keychain`처럼
연결 상태가 나옵니다. 설정 창에서도 같은 값을 고칠 수 있습니다.

## 사용법

### 바

<!-- screenshots: docs/images/bar-*.png (added after the live pass) -->

1. 조작할 앱(예: Chrome)을 앞에 띄웁니다. 화면 아래 가운데에 바가 "말하려면 ⌥Space"라고
   떠 있습니다.
2. **⌥Space**를 누르고 말합니다. 바를 클릭해도 됩니다. 글자로 입력하려면 바 오른쪽의
   키보드 버튼을 누릅니다.
3. 에이전트가 화면을 읽고 바로 움직입니다. 바에는 지금 하는 일과 단계 수가 나오고 끝나면
   단계 수와 걸린 시간이 잠깐 나온 뒤 대기 상태로 돌아갑니다.
4. 작업 중에 바를 클릭하면 펼쳐져서 단계 목록과 입력창이 나옵니다. 다시 클릭하거나 입력창에서 Esc를 누르면
   접힙니다. 입력창에 이어서 말을 적고 Return을 누르면 같은 세션에서 처리합니다. 작업 중에
   새로 말하면 하던 계획을 고칩니다.
5. 에이전트가 움직이는 중에 입력창을 눌러 글자를 치려고 하면 일시정지합니다. 다른 앱에서
   클릭하거나 키보드를 쓸 때와 같습니다. 이어서 하려면 명령을 보내면 됩니다.
6. 멈추려면 바의 **멈춤**을 누르거나 아무 곳이나 클릭하거나 키를 누릅니다. 에이전트는 멈추기만
   하고 맥락은 유지합니다. 처음부터 다시 하려면 펼친 바나 메뉴 막대의 **새 대화**를 누릅니다.
   에이전트가 작업 중일 때는 새 대화가 되지 않습니다.
7. 활동 로그는 메뉴 막대의 **활동 로그 열기…**, 설정은 **설정…**에 있습니다. 바가 거슬리면
   **바 숨기기**를 누르세요. ⌥Space를 누르면 다시 나옵니다.

되돌릴 수 없어 보이는 동작(보내기, 삭제, 결제 같은 단어, 낯선 단축키, 여러 줄 입력, 화면에 없는
요소 클릭)은 바가 호박색으로 바뀌며 묻습니다. 기본 버튼은 **거부**이고 **허용**은 바가 나타난
뒤 0.6초가 지나야 눌립니다. 확인이 열려 있는 동안에는 바가 숨겨져 있어도 나타납니다.

예시:

```text
크롬에서 네이버 열어줘
뉴스 눌러줘
뒤로 가줘
메모 앱에 '회의 10시' 라고 쓰고 저장해줘
```

### CLI

```bash
cd mac
swift run skydive --task "TextEdit 새 문서에 '안녕' 이라고 써줘"         # 실제 데스크톱
swift run skydive --sim --task "메모에 '하나' 라고 써줘" --task "저장해줘"   # 가상 데스크톱, 이어진 명령
swift run skydive --interactive                                              # 한 줄씩 계속 명령
swift run skydive --observe                                                  # 에이전트가 보는 화면(JSON) 확인
```

CLI는 셸 환경변수(`SKYDIVE_LLM_BASE_URL`, `SKYDIVE_LLM_MODEL`, `SKYDIVE_LLM_API_KEY` 등)를
읽습니다. `scripts/run-local-llm.sh`는 키체인에서 키를 꺼내고 필요하면 터널을 연 뒤 CLI를
실행합니다. 전체 변수 목록은 [docs/PROTOCOL.md](docs/PROTOCOL.md)에 있습니다.

### 설정 한눈에 보기

| defaults 키 (앱) | 환경변수 (CLI) | 기본값 |
|---|---|---|
| `LLMBaseURL` | `SKYDIVE_LLM_BASE_URL` | `http://127.0.0.1:30590/v1` |
| `LLMModel` | `SKYDIVE_LLM_MODEL` | `qwen4-35b-a3b` |
| `LLMAPI` | `SKYDIVE_LLM_API` | `openai` |
| `ReasoningEffort` | `SKYDIVE_REASONING_EFFORT` | `low` |
| `SendScreenshot` | `SKYDIVE_SEND_SCREENSHOT` | 꺼짐 (켜면 바뀐 영역의 작은 이미지를 함께 보냄) |
| `UseSystemCursor` | `SKYDIVE_SYSTEM_CURSOR=1` | 꺼짐 (켜면 예전처럼 실제 커서를 움직여 클릭) |
| `KeychainService` / `KeychainAccount` | `SKYDIVE_KEYCHAIN_SERVICE` / `SKYDIVE_KEYCHAIN_ACCOUNT` | `open-skydive` / `llm-api-key` |
| `SSHHost` / `SSHForward` | `SKYDIVE_SSH_HOST` / `SKYDIVE_SSH_FORWARD` | 없음 (터널 안 씀) |
| `BarPlacement` | (앱 전용) | `bottom` (`bottom` 또는 `top`) |
| `BarShowWhenIdle` | (앱 전용) | 켜짐 (끄면 대기 중에는 바를 숨김) |

설정 창(메뉴 막대의 **설정…**)은 위 표의 값을 같은 defaults에 씁니다. 바 위치와 대기 중 표시는 바로
적용되고, LLM 관련 값은 새 대화부터, 스크린샷과 시스템 커서는 앱을 다시 열면 적용됩니다. SSH 호스트나
포워딩을 바꾸면 이미 열린 터널이 닫힌 뒤에 적용됩니다. API 키는 키체인에만 있고 설정 창에 보이지
않습니다. `SKYDIVE_*` 환경변수는 CLI만 읽습니다. 앱은 읽지 않습니다.

## 어떻게 빠른가

자세한 설계와 측정은 [docs/LIVE.md](docs/LIVE.md)에 정리했습니다. 핵심은 다음과 같습니다.

- **매번 처음부터 읽지 않습니다.** 세션 전체가 덧붙이기만 하는 기록 하나입니다. 말한 내용,
  화면(처음 한 번만 전체, 이후엔 바뀐 요소만), 실행한 동작과 결과가 차례로 쌓입니다. 앞부분을
  한 글자라도 고치면 서버 캐시가 통째로 무효가 되기 때문에, 절대 고치지 않습니다.
- **기다리지 않고 확인합니다.** 정해진 시간만큼 쉬는 대신, 화면이 멈춘 순간 바로 다음 단계로
  넘어갑니다.
- **필요한 부분만 봅니다.** 바뀐 영역과 그 부분의 작은 이미지만 보냅니다. 256×128 크기면
  약 100토큰으로, 전체 화면(약 1,000토큰)의 10분의 1입니다.

| 측정 (`qwen4-35b-a3b`, vLLM) | 결과 |
|---|---|
| UI 1.1만 토큰을 처음 읽기 | 첫 토큰까지 2,038 ms |
| 같은 기록에 변화만 덧붙이기 | 104–218 ms |
| 실제 Chrome, 이어서 말한 "뉴스 눌러줘" | 명령 후 첫 동작까지 411 ms |

## 안전장치와 한계

막아 둔 것:

- 터미널, 스크립트 편집기, 단축어, 키체인, 비밀번호 관리자, 시스템 설정, 활동 모니터, 콘솔,
  코드 편집기와 IDE(Xcode, VS Code, Cursor 등)는 읽지도
  조작하지도 않습니다. 이런 앱을 열려고 하면 바에서 확인을 받습니다.
- 확인 게이트는 "모르면 묻기" 원칙입니다. 위험한 단어, 허용 목록에 없는 단축키, 여러 줄 입력,
  현재 화면에 없는 요소 클릭은 모두 확인을 받습니다.
- 화면 속 글자는 이스케이프해서 넣습니다. 웹페이지 문구가 사용자 명령인 척할 수 없습니다.
- 앱은 자기 번들 안의 코어만 실행합니다. 자식 프로세스에는 허용한 환경변수만 넘깁니다.
- 로그 파일(`~/Library/Logs/OpenSkydive.log`)은 본인만 읽을 수 있습니다. 입력한 글자는 길이만
  남깁니다.

알려진 한계:

- 같은 사용자 권한으로 도는 악성 프로세스가 앱 설정(defaults)을 바꾸거나 로컬 포트를 먼저
  차지하는 공격까지 막지는 못합니다. 메뉴 막대 상태의 LLM 주소를 확인하세요.
- 키워드와 규칙 기반 안전장치라서 모든 위험을 잡지는 못합니다. 별도 분류 모델은 아직
  계획 단계입니다.
- 모니터가 여러 대면 키보드 포커스가 있는 앱을 대상으로 하고 화면 변화 감지는 메인
  모니터만 봅니다.
- 자동화 도구가 띄운 Chrome(예: Playwright)은 페이지 내용을 내보내지 않을 수 있습니다.
- 에이전트 전용 커서는 macOS 비공개 함수(`CGEventSetWindowLocation`)를 씁니다. 나중에 macOS에서
  이 함수가 없어지면 실제 커서로 클릭하는 방식으로 자동 전환됩니다. 키 입력은 여전히 맨 앞 앱으로
  갑니다.

보안 문제는 GitHub의 **Security → Report a vulnerability**로 비공개 제보해 주세요.

## 개발

```bash
(cd core && cargo test && cargo clippy --all-targets)
(cd mac && swift build && swift test)
bash scripts/e2e.sh          # Swift ↔ Rust ↔ mock LLM, 라이브 모드 통합 테스트 포함
```

## 라이선스

[MIT](LICENSE)
