<h1 align="center">Open Skydive</h1>

<p align="center">
  <b>말로 시키면 내 Mac을 대신 조작하는 AI 에이전트</b><br>
  내 서버의 LLM으로 돌아가는 오픈소스 computer use · macOS 네이티브 · 빠른 응답
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue.svg"></a>
  <img alt="macOS 13+" src="https://img.shields.io/badge/macOS-13%2B-black?logo=apple">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white">
  <img alt="Rust" src="https://img.shields.io/badge/Rust-stable-000000?logo=rust">
  <a href="https://github.com/falcons-eyes/open-skydive/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/falcons-eyes/open-skydive"></a>
</p>

<p align="center">
  <a href="https://github.com/falcons-eyes/open-skydive/releases/latest"><b>다운로드</b></a> ·
  <a href="#빠른-시작">빠른 시작</a> ·
  <a href="#사용법">사용법</a> ·
  <a href="#설정">설정</a> ·
  <a href="#안전장치와-한계">안전장치</a> ·
  <a href="#어떻게-빠른가">어떻게 빠른가</a> ·
  <a href="#개발">개발</a>
</p>

---

## 시연 영상

### 말로 웹 검색하기 (Chrome)

말로 시키면 에이전트가 Chrome에서 네이버를 열어 검색하고 뉴스 탭으로 넘어갑니다.

<p align="center">
  <a href="docs/media/floating-bar-demo.mp4">
    <img src="docs/media/floating-bar-demo.gif" width="720" alt="플로팅 바로 음성 명령을 내리자 에이전트가 Chrome에서 네이버를 열고 뉴스를 검색하는 장면">
  </a>
  <br><sub>클릭하면 원본 MP4(소리 포함)를 볼 수 있습니다.</sub>
</p>

### 말로 Blender 애니메이션 만들기

Blender는 접근성 정보를 거의 주지 않습니다. 그래도 에이전트가 화면 이미지를 보고 직접 클릭하고 값을 입력합니다.
말은 "네모 박스를 위아래·좌우로 움직이게 애니메이션 넣어줘", "이제 플레이 해 봐" 두 마디뿐이었고
키보드와 마우스는 한 번도 만지지 않았습니다.

<p align="center">
  <a href="docs/media/blender-demo.mp4">
    <img src="docs/media/blender-demo.gif" width="720" alt="음성 명령으로 Blender에서 큐브에 키프레임을 넣어 위아래·좌우로 움직이는 애니메이션을 만드는 장면">
  </a>
  <br><sub>클릭하면 원본 MP4를 볼 수 있습니다.</sub>
</p>

---

## 어떤 프로젝트인가요

OpenAI가 소개한 실시간 computer use(Skydive)를 보고 그 속도가 어디서 나오는지 추론해서 직접
만든 오픈소스 구현입니다. OpenAI와 관계는 없습니다.

- **말로 시킵니다.** ⌥Space를 누르고 말하거나 글로 입력하면 됩니다. 음성 인식은 기기 안에서 처리합니다.
- **내 모델을 씁니다.** OpenAI 또는 Anthropic 호환 API를 제공하는 서버(예: vLLM)면 됩니다.
  API 키는 키체인에만 저장합니다.
- **빠릅니다.** 이어지는 단계는 0.1–0.3초 만에 시작합니다. 원리는 [어떻게 빠른가](#어떻게-빠른가)에서
  설명합니다.
- **여러 앱을 다룹니다.** Chrome 같은 브라우저, TextEdit·메모 같은 일반 앱과 메뉴 막대는 물론
  Blender처럼 화면을 직접 그리는 앱도 조작합니다.
- **내 마우스를 뺏지 않습니다.** 에이전트는 보라색 전용 커서로 움직이므로 작업 중에도 내 마우스는
  자유롭게 쓸 수 있습니다.
- **위험한 동작은 먼저 묻습니다.** 규칙은 [안전장치와 한계](#안전장치와-한계)에 자세히 적었습니다.

> **English.** A voice-driven computer-use agent for macOS that runs on your own LLM server
> (any OpenAI/Anthropic-compatible API, e.g. vLLM). It acts with its own virtual pointer and
> streams actions as they are parsed; follow-up steps start in ~0.2 s. Not affiliated with OpenAI.

> [!WARNING]
> 실험 단계인 프로젝트입니다. 이 앱은 손쉬운 사용·화면 기록 권한을 받아 실제 앱을 조작합니다.
> 중요한 계정에 로그인된 환경이라면 동작을 지켜보면서 쓰세요.

---

## 빠른 시작

### 1. 앱 설치하기

**내려받기 (Apple Silicon Mac)**

1. [Releases](https://github.com/falcons-eyes/open-skydive/releases/latest)에서
   `Open-Skydive-<버전>-macOS-arm64.zip`을 내려받아 압축을 풉니다.
2. `Open Skydive.app`을 `응용 프로그램` 폴더로 옮깁니다.
3. 아직 Apple 공증을 받지 않은 빌드여서 처음 열면 macOS가 실행을 막습니다. 이때 **시스템 설정 →
   개인정보 보호 및 보안**에서 **그래도 열기**를 누르세요. 터미널에서는 아래 명령으로도 풀 수 있습니다.

   ```bash
   xattr -dr com.apple.quarantine "/Applications/Open Skydive.app"
   ```

**소스에서 빌드 (Intel Mac 포함)**

Xcode Command Line Tools(`xcode-select --install`)와
[Rust](https://rustup.rs)가 필요합니다. 첫 빌드에는 5–10분쯤 걸립니다.

```bash
git clone https://github.com/falcons-eyes/open-skydive.git
cd open-skydive
bash scripts/build-app.sh --install     # ~/Applications/Open Skydive.app 에 설치
```

키체인에 "Apple Development" 인증서가 있으면 그 인증서로 서명하므로 다시 빌드해도 macOS 권한이
유지됩니다. 인증서가 없으면 임시(ad-hoc) 서명이 되어 빌드할 때마다 권한을 다시 줘야 합니다.

### 2. LLM 서버 연결하기

OpenAI 또는 Anthropic 호환 API를 제공하는 서버가 필요합니다. 개발할 때는 vLLM으로 띄운
`qwen4-35b-a3b`를 썼습니다.

먼저 API 키를 키체인에 저장합니다. 아래 명령을 실행하면 키를 입력하라는 프롬프트가 뜹니다.

```bash
security add-generic-password -s open-skydive -a llm-api-key -w
```

서버 주소와 모델 이름도 적어 둡니다. 앱을 실행한 뒤 메뉴 막대의 **설정…**에서 바꿔도 됩니다.

```bash
D=dev.falconeyes.openskydive
defaults write $D LLMBaseURL "http://127.0.0.1:30590/v1"   # 서버 주소
defaults write $D LLMModel   "qwen4-35b-a3b"               # 모델 이름
defaults write $D LLMAPI     "openai"                      # openai | anthropic
```

원격 서버라면 `https://`로 접속하거나 [SSH 터널](#ssh-터널)을 쓰세요. 앱은 API 키를 평문 HTTP로 다른
컴퓨터에 보내지 않습니다.

### 3. 실행하고 권한 주기

앱을 열면 macOS가 차례로 권한을 묻습니다.

| 권한 | 용도 | 필수 여부 |
|---|---|---|
| 손쉬운 사용 | 화면 요소 읽기, 클릭·키 입력 | 필수 |
| 마이크, 음성 인식 | 음성 명령 | 음성을 쓸 때 |
| 화면 기록 | 화면 변화 감지, 앱 화면 이미지 | 선택 (없으면 접근성 정보만으로 동작) |

화면 아래 가운데에 바가 "말하려면 ⌥Space"라고 떠 있으면 준비가 끝났습니다. 메뉴 막대 아이콘을
열면 `Accessibility: ok`, `LLM: 127.0.0.1:30590 · API key: keychain`처럼 연결 상태가 보입니다.

### 서버 없이 먼저 체험하기

소스를 받았다면 가짜 LLM 서버(`mock-llm`)와 가상 데스크톱으로 전체 흐름을 돌려 볼 수 있습니다.
네트워크도, API 키도, 권한도 필요 없습니다.

```bash
bash scripts/e2e.sh
```

---

## 사용법

### 바

![대기 중인 바: "말하려면 ⌥Space"와 키보드 버튼](docs/images/bar-idle.png)

1. 조작할 앱(예: Chrome)을 앞에 띄웁니다.
2. **⌥Space**를 누르거나 바를 클릭한 뒤 말합니다. 글로 입력하려면 바 오른쪽의 키보드
   버튼을 누르세요. 말을 멈추고 0.7초가 지나면 끝난 것으로 봅니다.
3. 에이전트가 화면을 읽고 바로 움직이는 동안 바에는 지금 하는 일과 단계 수가 나옵니다. 끝나면 걸린
   시간을 잠깐 보여 준 뒤 대기 상태로 돌아갑니다.
4. 이어서 말하면 같은 세션에서 처리합니다. 앞 명령을 기억하므로 "뒤로 가줘", "아까 그거 다시"처럼 말해도 됩니다.

| 하고 싶은 일 | 방법 |
|---|---|
| 진행 상황 자세히 보기 | 작업 중에 바를 클릭하면 단계 목록과 입력창이 펼쳐집니다 |
| 멈추기 | 바의 **멈춤**, 또는 아무 곳이나 클릭하거나 키를 누릅니다 (맥락은 유지) |
| 처음부터 다시 | 펼친 바나 메뉴 막대의 **새 대화** |
| 활동 로그 보기 | 메뉴 막대의 **활동 로그 열기…** |
| 바 숨기기 | 메뉴 막대의 **바 숨기기** (⌥Space를 누르면 다시 나옵니다) |

작업 중에 내가 클릭이나 스크롤을 하거나 키보드를 쓰면 에이전트는 바로 일시정지합니다. 마우스를
옮기기만 할 때는 멈추지 않습니다.

### 명령 예시

```text
크롬에서 네이버 열어줘
뉴스 눌러줘
뒤로 가줘
메모 앱에 '회의 10시' 라고 쓰고 저장해줘
서식 메뉴에 어떤 항목이 있는지 알려줘
블렌더에서 큐브 위치를 X 1, Y 2, Z 0.5로 맞춰줘
```

### 확인 요청

되돌릴 수 없어 보이는 동작 앞에서는 바가 호박색으로 바뀌며 확인을 받습니다. 어떤 동작이 해당하는지는
[안전장치와 한계](#안전장치와-한계)에 정리했습니다. 기본 버튼은 **거부**입니다. 바가 뜨는 순간
누르던 클릭이 허용으로 들어가지 않도록 **허용**은 바가 나타나고 0.6초가 지나야 눌립니다. 확인
문구에는 화면 속 글자 대신 실제로 실행될 내용(누를 요소, 입력할 글자)이 나옵니다.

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

---

## 설정

설정은 메뉴 막대의 **설정…**에서 바꾸거나 `defaults write dev.falconeyes.openskydive <키> <값>`으로
적습니다. 다른 프로세스가 환경변수를 심어 앱 권한을 빌려 쓰지 못하도록 앱은 보안상 셸 환경변수를
읽지 않습니다.

| defaults 키 (앱) | 환경변수 (CLI) | 기본값 | 설명 |
|---|---|---|---|
| `LLMBaseURL` | `SKYDIVE_LLM_BASE_URL` | `http://127.0.0.1:30590/v1` | LLM 서버 주소 |
| `LLMModel` | `SKYDIVE_LLM_MODEL` | `qwen4-35b-a3b` | 모델 이름 |
| `LLMAPI` | `SKYDIVE_LLM_API` | `openai` | `openai` 또는 `anthropic` |
| `ReasoningEffort` | `SKYDIVE_REASONING_EFFORT` | `low` | `none`, `low`, `high` (`low` 권장) |
| `Vision` | (앱 전용) | 켜짐 | Blender처럼 접근성 정보가 부족한 앱은 창 이미지를 보고 조작 |
| `SendScreenshot` | `SKYDIVE_SEND_SCREENSHOT` | 꺼짐 | 바뀐 영역의 작은 이미지를 함께 보냄 |
| `SilenceTimeout` | (앱 전용) | `0.7` | 말이 끝났다고 볼 침묵(초, 0.4–2) |
| `UseSystemCursor` | `SKYDIVE_SYSTEM_CURSOR=1` | 꺼짐 | 켜면 전용 커서 대신 실제 커서를 움직여 클릭 |
| `KeychainService` / `KeychainAccount` | `SKYDIVE_KEYCHAIN_SERVICE` / `SKYDIVE_KEYCHAIN_ACCOUNT` | `open-skydive` / `llm-api-key` | API 키를 찾을 키체인 항목 |
| `SSHHost` / `SSHForward` | `SKYDIVE_SSH_HOST` / `SKYDIVE_SSH_FORWARD` | 없음 | SSH 터널 (아래 참고) |
| `BarPlacement` | (앱 전용) | `bottom` | 바 위치 (`bottom` 또는 `top`) |
| `BarShowWhenIdle` | (앱 전용) | 켜짐 | 끄면 대기 중에는 바를 숨김 |

바 위치와 대기 중 표시는 바꾸는 즉시 적용됩니다. LLM 관련 값은 새 대화부터 반영됩니다. 이미지·커서 설정은 앱을
다시 열어야 적용됩니다. 화면 이미지는 내가 설정한 LLM 서버로만 보냅니다.

### SSH 터널

LLM 서버에 SSH로만 접속할 수 있다면 앱이 필요할 때 직접 터널을 엽니다. 아래 두 값이 모두 있어야 동작합니다.
로컬 쪽 주소로는 `127.0.0.1`만 받습니다.

```bash
defaults write dev.falconeyes.openskydive SSHHost    "my-gpu-box"                       # ~/.ssh/config 의 호스트 이름
defaults write dev.falconeyes.openskydive SSHForward "127.0.0.1:30590:127.0.0.1:8000"   # 로컬포트:원격호스트:원격포트
```

---

## 안전장치와 한계

**막아 둔 것**

- 터미널, 스크립트 편집기, 단축어, 키체인, 비밀번호 관리자, 시스템 설정, 활동 모니터, 콘솔,
  코드 편집기와 IDE(Xcode, VS Code, Cursor 등)는 읽지도 조작하지도 않습니다.
- 확인 게이트는 "모르면 묻기" 원칙을 따릅니다. 아래 동작은 모두 확인을 거칩니다.
  - 보내기·삭제·결제 같은 단어가 든 버튼, 허용 목록에 없는 단축키, 여러 줄 입력, 현재 화면에 없는
    요소 클릭
  - 종료·닫기·되돌리기 같은 메뉴 항목, 그리고 메뉴가 열린 상태의 Return·Enter·Space
  - Blender·MATLAB처럼 코드를 실행할 수 있는 앱에 코드처럼 보이는 글자를 입력할 때
- 좌표 클릭은 그 자리에 버튼 같은 컨트롤이 있으면 거부합니다. 컨트롤은 반드시 이름
  검사를 거치는 id 클릭으로만 누릅니다.
- 앱 이름 메뉴(종료·숨기기·서비스가 있는 메뉴)의 항목은 에이전트에게 보여 주지 않습니다.
- 화면 속 글자는 이스케이프해서 넣습니다. 그래서 웹페이지 문구가 사용자 명령인 척할 수 없습니다.
- 앱은 자기 번들 안의 코어만 실행하고 자식 프로세스에는 허용한 환경변수만 넘깁니다.
- 로그 파일(`~/Library/Logs/OpenSkydive.log`)은 본인만 읽을 수 있으며 입력한 글자는 내용 없이 길이만
  기록합니다.

**알려진 한계**

- 안전장치는 키워드와 규칙으로 동작하므로 모든 위험을 잡지는 못합니다. 별도 분류 모델은 아직 계획
  단계입니다.
- 악성 프로세스가 같은 사용자 권한으로 앱 설정을 바꾸거나 로컬 포트를 먼저 차지하는 공격까지는
  막지 못합니다. 메뉴 막대 상태에 나오는 LLM 주소를 확인하세요.
- 키 입력은 맨 앞 앱으로 갑니다. 모니터가 여러 대면 키보드 포커스가 있는 앱을 대상으로 삼으며 화면
  변화는 메인 모니터에서만 감지합니다.
- Chrome 계열 브라우저는 앱 전용 클릭을 받지 않아서 웹 페이지의 링크는 실제 커서로
  누릅니다. 커서는 약 20 ms 만에 원래 자리로 돌아오며 누르기 직전에는 그 위치에 정말 그 요소가
  있는지 확인합니다.
- 전용 커서는 macOS 비공개 함수(`CGEventSetWindowLocation`)를 씁니다. 나중에 macOS에서 이 함수가
  사라지면 좌표 클릭과 드래그는 내 마우스를 빌리는 대신 실패로 처리됩니다.
- Blender에서는 `g`·`r`·`s`처럼 실제 커서를 따라가는 도구 대신 입력란에 값을 직접 넣습니다.
- 자동화 도구가 띄운 Chrome(예: Playwright)은 페이지 내용을 내보내지 않을 수 있습니다.

보안 문제는 GitHub의 **Security → Report a vulnerability**로 비공개 제보해 주세요.

---

## 어떻게 빠른가

자세한 설계와 측정은 [docs/LIVE.md](docs/LIVE.md)에 정리했습니다.

- **매번 처음부터 읽지 않습니다.** 세션 전체를 기록 하나로 두고 뒤에 덧붙이기만 합니다. 말한 내용,
  화면(처음 한 번만 전체, 이후엔 바뀐 요소만), 실행한 동작과 결과가 차례로 쌓입니다. 앞부분은
  한 글자만 고쳐도 서버 캐시가 통째로 무효가 되므로 절대 고치지 않습니다.
- **말이 끝나기 전에 준비합니다.** 앱을 켜면 바로 서버와 연결해 시스템 프롬프트를 미리 읽혀 둡니다.
  말을 시작하는 순간에는 화면을 읽어 캐시를 데웁니다.
- **응답을 다 기다리지 않습니다.** 모델이 동작 한 줄을 쓰자마자 실행합니다.
- **화면이 멈추면 곧바로 넘어갑니다.** 정해진 시간만큼 기다리지 않고 화면을 계속 지켜봅니다.
- **필요한 부분만 봅니다.** 바뀐 영역과 그 부분의 작은 이미지만 보냅니다. 256×128 크기 이미지는 약
  100토큰으로 전체 화면(약 1,000토큰)의 10분의 1입니다.

| 측정 (`qwen4-35b-a3b`, vLLM) | 결과 |
|---|---|
| UI 1.1만 토큰을 처음 읽기 | 첫 토큰까지 2,038 ms |
| 같은 기록에 변화만 덧붙이기 | 104–218 ms |
| 실제 Chrome, 이어서 말한 "뉴스 눌러줘" | 명령 후 첫 동작까지 411 ms |

---

## 개발

### 구조

```
┌──────────────── macOS ────────────────┐   NDJSON    ┌──────────── Rust core ────────────┐   HTTP/SSE   ┌──────── LLM 서버 ────────┐
│ Open Skydive.app (바, 음성)            │ ◀─────────▶ │ skydive-agent                     │ ───────────▶ │ OpenAI / Anthropic 호환   │
│  · 접근성 트리·창 이미지·화면 스트림   │   stdio     │  · 영속 타임라인(라이브 모드)      │              │ (예: vLLM + qwen4-35b-a3b)│
│  · 전용 커서 클릭·키 입력·메뉴 막대    │             │  · 스트리밍 파서 → 즉시 실행       │              └───────────────────────────┘
│  · 바 안의 확인, 사용자 개입 감지      │             │  · 안전 게이트, 루프 감지, 압축    │
└───────────────────────────────────────┘             └───────────────────────────────────┘
```

| 경로 | 내용 |
|---|---|
| `mac/` | Swift 패키지: `SkydiveKit`(프로토콜·세션), `SkydiveMac`(접근성·전용 커서·ScreenCaptureKit), `skydive` CLI, `SkydiveApp`(바·메뉴 막대·설정 창) |
| `core/` | Rust 워크스페이스: `skydive-core`, `skydive-agent`, `mock-llm`(테스트용 가짜 서버) |
| `scripts/` | `e2e.sh`(LLM 없이 전체 테스트), `build-app.sh`(앱 빌드·서명·설치), `run-local-llm.sh` |
| `docs/` | [LIVE.md](docs/LIVE.md)(라이브 모드 설계·측정), [PROTOCOL.md](docs/PROTOCOL.md), [ARCHITECTURE.md](docs/ARCHITECTURE.md), [RESEARCH.md](docs/RESEARCH.md) |

### 테스트

```bash
(cd core && cargo test && cargo clippy --all-targets)
(cd mac && swift build && swift test)
bash scripts/e2e.sh          # Swift ↔ Rust ↔ mock LLM, 라이브 모드 통합 테스트 포함
```

---

## 라이선스

[MIT](LICENSE)

<!-- HUMANIZE-SUMMARY
route: heavy | genre: essay (README·사용자 매뉴얼, 합쇼체 유지)
chars: 원본 11,420 → 최종 11,510 (본문 기준)
gate(1차): 문자 변경률 3.2% [전문] OK · 문장 터치율 27.7% (88/318) · golden PASS · 대구 스킵(원문 < 5) · 서법 FAIL 1문장 → finalize에서 복구
grade: WARN → corrected (finalize 보정 7건, fidelity 위반 0건 잔존)
self-check: 헤딩·표·코드블록·명령·HTML·링크·이미지 경로·인라인 코드·수치·고유명사·영문 blockquote 원문과 동일 확인
categories: C-2/J-1/C-4/E-2 볼드 머리말 병렬 완화 · A-18 관형절 중첩 분할 · I-3/A-11 "~하려는 것입니다/~위해서입니다" 꼬리 정리 · E-1/E-3 단문 연쇄 일부 연결
highlights:
- "터미널에서는 이 명령으로 풀 수 있습니다" 가능 서법 복구 (윤문본 "풀립니다"로 소실됐던 것)
- "0.1–0.3초 안에" → 원문대로 "만에", "무엇이든 됩니다"·"명령이 끝난" 등 원문에 없던 강조·해석 제거
- "쉬지 않고 확인합니다" 머리말을 바로 앞 항목과 겹치지 않게 "화면이 멈추면 곧바로 넘어갑니다"로 정리
- 「확인 요청」 문단의 과도하게 긴 줄을 다시 줄바꿈 (렌더링 결과 동일)
residual:
- 문서 레벨 중복(키체인 저장, 내 마우스 유지·일시정지, 속도 수치, 안전장치 설명)은 정보 삭제 금지 원칙에 따라 문장 단위로만 다듬고 구조는 남김
- README 특성상 30~45자 합쇼체 단문 리듬은 의도적으로 상당 부분 유지
-->
