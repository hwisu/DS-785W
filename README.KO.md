# Epson WorkForce DS-785W 맥 사용 안내

[English](README.md) · [다운로드](https://github.com/hwisu/DS-785W/releases)

**Epson WorkForce DS-785W** 양면 자동급지(ADF) 스캐너를 **Epson Scan 2나
제조사 드라이버 없이** macOS에서 바로 사용할 수 있는 독립형 스캔 앱
(**DS-785W Studio**)과 터미널 도구(`ds785w`)입니다.
독립 오픈소스 프로젝트(MIT 라이선스)이며 Seiko Epson Corporation의 공식 제품이
아닙니다.

## 1. 설치하기

1. [Releases](https://github.com/hwisu/DS-785W/releases)에서
   `DS-785W-<버전>.pkg` 설치 파일을 받습니다.
2. `.pkg` 파일을 실행합니다. 설치 프로그램은 macOS 언어 설정에 따라
   **한국어 / 영어**를 자동으로 표시합니다.
3. 안내에 따라 **DS-785W Studio.app**(`/Applications`)과 선택 항목인
   `ds785w` 터미널 도구(`/usr/local/bin`)를 설치합니다.
4. **응용 프로그램** 폴더 또는 Spotlight에서 **DS-785W Studio**를 실행합니다.

**설치 전 보안 안내**

- 설치 파일은 **개발자 서명이 없는 파일**입니다. macOS에서 개발자를 확인할 수
  없다며 차단할 수 있습니다. 이 저장소의 Releases에서만 내려받고, 프로젝트를
  신뢰할 때 설치하세요. Gatekeeper를 시스템 전체에서 끄지 마세요.
- 차단될 때는 `.pkg` 파일을 **우클릭 → 열기**로 실행하거나, 터미널에서 아래
  명령으로 설치할 수 있습니다:
  ```sh
  sudo installer -pkg ~/Downloads/DS-785W-1.3.0.pkg -target /
  ```
- 백그라운드 데몬, 로그인 항목, 커널 확장은 설치하지 않습니다.

## 2. 주요 기능

- **Epson 소프트웨어 완전 독립 (USB · Wi-Fi):**
  macOS IOKit USB(`0x04B8:01A3`), 네트워크 ESC/I-2(TCP 1865 `ISPacket`),
  Wi-Fi AirScan(`eSCL`)을 직접 구현했습니다. Epson Scan 2와 관련 드라이버를
  모두 삭제한 환경에서도 정상 동작합니다.
- **강화된 기본값(Sensible Defaults)과 두 가지 스캔 모드:**
  - **300 dpi 고속 (기본 권장):** 하드웨어 JPEG 품질 `90`, 페이지별 색상 자동
    분리(컬러·회색조·흑백 1비트 무손실), 무손실 허프만 최적화(`maxDiff = 0`),
    빈 뒷면 자동 제거, Apple Vision 한/영 검색 PDF·스마트 파일명, 스캔 후 Finder
    자동 표시를 기본으로 제공합니다.
  - **600 dpi 고급 (센서 광학 최대):** 600 dpi 고화질 원시 캡처(JPEG Q=98 ·
    감마 1.8 · 기기 공장 색 보정 행렬 유지) 수신 후 Mac에서 2D Retinex 조명 정규화, Guided
    노이즈 제거, 적응형 샤픈, 4변 서브픽셀 기울기 보정, 페이지별 3종 색상 자동
    분리(컬러 24비트 / 회색조 8비트 / 흑백 1비트 무손실 `/FlateDecode`),
    표준화된 JPEG 양자화 + 무손실 허프만 압축, Apple Vision 한/영 검색 가능 PDF
    생성을 병렬 수행합니다.
- **리액티브 UI 스케일링 · 이미지 최적화 · 실시간 1:1 전/후 비교:**
  - 창 크기를 조절하면 글자 크기·여백·좌우 컬럼 비율·전/후 미리보기가 컴팩트
    1열(`400×500`)부터 대형 모니터(`1560×1080+`)까지 자연스럽게 함께 커집니다.
  - 문서 프리셋(`원본`, `텍스트`, `텍스트+사진`, `사진`, `서식` 및 권장 표시),
    저장 폴더 원클릭 버튼(`문서/Scans`·`데스크톱`·`다운로드`), 배경 제거(`끔 / 표준 / 높음`
    — 표준 모드에서는 교재 회색 도표 음영과 컬러 챕터 배너 색감을 보존),
    텍스트 향상, 기울기 보정, 자동 회전, 색 제거/강조, 망점 제거, 펀치 구멍 제거,
    가장자리 채우기, 빈 페이지 감도, 밝기·대비·감마 조절을 모두 지원합니다.
  - 실제 스캔 파이프라인으로 렌더링하는 **전체 원고 / 글자·비침 1:1 /
    도표·망점 1:1** 미리보기, 순백(`#FFFFFF`) 기준 테두리, 실시간 픽셀 측정
    지표(종이 밝기·뒷면 비침 감소율·글자 선명도·회색 도표 명암차)를 제공합니다.
- **본체 터치스크린 Push Scan(USB·Wi-Fi) 및 사설망 보안 강화:**
  USB 직접 수신(`SRDY` + 인터럽트)과 Wi-Fi Push Scan(공인 인터페이스 바인딩
  차단 · 사설 서브넷 전용 바인딩 · ESC/I-2 기기 신원 검증 · 직전/현재 설정
  자동 연동)을 모두 단독으로 지원합니다.
- **네트워크 속도 연동 전송 최적화 · 출력 포맷 선택 · 메뉴막대 상주:**
  Wi-Fi 링크 속도에 맞춰 전송 버퍼(`#BSZ`), 폴링 간격, 600 dpi 하드웨어 JPEG
  품질을 자동 조절하며, **검색 가능 PDF / 무손실 PNG / 고화질 JPEG / 다중 TIFF**
  출력과 메뉴막대·`LaunchAgent` 백그라운드 상주(`ds785w agent install`)를
  지원합니다.
- **쉬운 설명·시각적 전/후 가이드 & 3계층 모듈 아키텍처:**
  모든 설정과 하드웨어 레지스터에 쉬운 한국어 설명·실제 픽셀/모식도 전/후
  미리보기·빠른 값 선택 칩을 제공하며, 순수 드라이버(`ScannerDriverKit`,
  `AppKit` 무의존·다기종 프로필·스트리밍 eSCL) / 문서 파이프라인
  (`DocumentScanPipeline`) / 워크플로·앱(`DS785WCore`·`DS785WStudio`) 3계층으로
  분리되어 있습니다.
- **기기 유지보수 및 카운터 관리:**
  롤러 키트 카운터, 용지 걸림 횟수, 기구 오프셋(상단/이송 보정), 절전/자동 전원
  끄기 시간, 센서 유리 오염 감도, 하드웨어 청소·보정을 앱과 CLI에서 바로 제어할
  수 있습니다.

## 3. 터미널 도구 (`ds785w`)

`.pkg` 설치 시 `/usr/local/bin/ds785w`에 함께 설치되며, 앱 내부
(`DS-785W Studio.app/Contents/MacOS/ds785w`)에도 내장되어 있어 앱의
**메뉴 → 터미널 도구(ds785w) PATH 등록**으로 바로 연결할 수도 있습니다.

```sh
# 기본값으로 바로 스캔 (300 dpi 양면 · 색상 자동 분리 · 빈 면 제거 · 한/영 OCR 검색 PDF)
ds785w scan

# 고속 / 고급 단축 명령 + 정확한 출력 PDF 파일 경로 지정
ds785w fast -o ~/Desktop/receipt.pdf
ds785w hq   -o ~/Desktop/book.pdf --punch-holes --auto-rotate

# 빨간 서식선 제거(회색조 자동 전환) + JSON 출력
ds785w scan --color gray --dropout red --bg-removal standard -o ~/Desktop/form.pdf --json

# 기존 이미지(PNG/JPG/TIFF) 또는 PDF 파일을 보정 + 한/영 검색 PDF로 변환
ds785w convert scan1.png scan2.png -o ~/Desktop/combined.pdf --bg-removal standard
ds785w convert old_scan.pdf -o ~/Desktop/clean_ocr.pdf --bg-removal high --auto-rotate

# 탐색 · 기기 상태/롤러 수명 조회 · 하드웨어 클리닝
ds785w discover --json
ds785w status
ds785w clean
ds785w --help
```

## 4. 호환성

- macOS 13.0 (Ventura) 이상
- 유니버설 바이너리 (**Apple Silicon `arm64` + Intel `x86_64`**)
- **Epson WorkForce DS-785W** (`USB 04B8:01A3` 및 Wi-Fi ESC/I-2 / eSCL) 기준
  설계 및 검증

## 5. 소스에서 빌드 및 제거

```sh
# 유닛 테스트 실행
make test

# 릴리스 앱 및 CLI 빌드
make build

# 한/영 유니버설 .pkg 설치 파일 빌드 (build/DS-785W-1.3.0.pkg 생성)
make pkg

# 로컬 설치 / 제거
sudo ./install.sh
sudo ./uninstall.sh
```

## 라이선스

MIT License — 자세한 내용은 [LICENSE](LICENSE)를 참고하세요.
