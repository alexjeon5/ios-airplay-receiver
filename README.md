# AirMirror (ios-airplay-receiver)

<img src="AirMirror/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="96" align="right" alt="icon">

iPhone의 **화면 미러링**(제어 센터 → 화면 미러링)을 받아서 iPad에 보여 주는 AirPlay 미러링 수신 앱입니다.
개인 사이드로딩용(AltStore / LiveContainer / Sideloadly)이고 App Store 배포용이 아닙니다.

- [FDH2/UxPlay](https://github.com/FDH2/UxPlay)의 C 라이브러리 `lib/`를 iOS로 이식했습니다.
  ([jqssun/android-airplay-server](https://github.com/jqssun/android-airplay-server)처럼 `lib/`만 빌드하고 `raop_callbacks_t`를 직접 구현합니다.)
- 영상: H.264 / H.265 → `AVSampleBufferDisplayLayer` (하드웨어 디코딩)
- 음성: 미러링 AAC-ELD, 오디오 전용 AirPlay(음악 앱 등) ALAC → `AudioConverter` → `AVAudioEngine`
- 앱이 화면에 떠 있을 때(포그라운드)만 동작합니다.

## 설치

[Releases](https://github.com/alexjeon5/ios-airplay-receiver/releases) 또는
[Actions → Build IPA](https://github.com/alexjeon5/ios-airplay-receiver/actions/workflows/build-ipa.yml)의 최신 실행에서
`AirMirror-ipa` 아티팩트(zip 안에 `AirMirror-x.y.z.ipa`)를 받습니다. **서명되지 않은 IPA**이므로 설치 도구가 사용자 Apple ID로 서명합니다.

### AltStore
1. iPad에 AltStore가 설치되어 있고, AltServer(또는 AltStore의 자체 갱신)가 동작하는 상태여야 합니다.
2. IPA를 iPad의 파일 앱에 저장합니다(AirDrop, iCloud Drive 등).
3. AltStore → **My Apps** → 왼쪽 위 **+** → IPA 선택.
4. 무료 Apple ID는 7일마다 AltStore에서 **Refresh**가 필요합니다.

### LiveContainer
1. IPA를 파일 앱에 저장합니다.
2. LiveContainer → **+** → IPA 선택 → 설치 후 실행.
3. LiveContainer 호스트 앱의 Info.plist에 `_airplay._tcp`, `_raop._tcp`가 이미 선언되어 있어 Bonjour 광고가 허용됩니다(2026-12 기준 LiveContainer 저장소에서 확인).
   처음 실행할 때 나오는 **로컬 네트워크** 권한 요청은 LiveContainer 이름으로 표시됩니다. 허용해야 합니다.

### Sideloadly (Windows / macOS)
1. iPad를 USB로 연결하고 Sideloadly에 IPA를 끌어 놓습니다.
2. Apple ID를 입력하고 **Start**. iPad의 설정 → 일반 → VPN 및 기기 관리에서 개발자를 신뢰합니다.

## 사용법

1. iPad와 iPhone을 **같은 Wi-Fi**에 연결합니다.
2. iPad에서 AirMirror를 엽니다. 처음 실행할 때 **로컬 네트워크 접근을 허용**합니다.
   화면에 "수신 대기 중"과 IP 주소가 보이면 준비된 것입니다.
3. iPhone에서 제어 센터 → **화면 미러링** → **AirMirror**를 고릅니다.
4. iPhone을 돌리면 iPad 화면도 따라 바뀝니다. 연결을 끊으려면 iPhone에서 "미러링 중단"을 누릅니다.
5. 음악 앱 같은 앱의 AirPlay 버튼으로 AirMirror를 고르면 오디오만 재생됩니다(앨범 아트 표시).

화면을 한 번 두드리면 오른쪽 위에 **디버그 오버레이 / 로그 / 설정** 버튼이 잠깐 나타납니다.

### 설정
| 항목 | 설명 |
|---|---|
| 서버 이름 | iPhone 목록에 보이는 이름 (기본 AirMirror) |
| PIN 사용 | 처음 연결하는 기기에 화면의 4자리 PIN 입력 요구. 한 번 페어링한 기기는 기억 |
| 최대 해상도 / fps | iPhone에 알리는 상한. 실제 해상도는 iPhone이 자기 화면 비율에 맞춰 정함 |
| H.265 허용 | AirPlay feature bit 42. 끄면 항상 H.264 |
| 네트워크 포트 | 기본은 UxPlay 고정 포트 TCP 7000/7100, UDP 6000/6001/7011. 겹칠 때만 변경 |
| 디버그 | fps·비트레이트·코덱·해상도 오버레이, 자세한 로그, **영상 파이프라인 자체 테스트** |

설정 화면을 닫으면 서버가 새 설정으로 다시 시작됩니다.

## 문제 해결

- **iPhone 목록에 AirMirror가 안 보임**
  - 같은 Wi-Fi인지 확인합니다. 게스트 네트워크나 "AP 격리"가 켜진 공유기는 기기끼리 통신을 막습니다.
  - iPad 설정 → 개인정보 보호 및 보안 → **로컬 네트워크**에서 AirMirror(또는 LiveContainer)를 켭니다.
  - 앱 안의 로그에 `DNS-SD self-check: "AirMirror" is visible` 줄이 있으면 광고 자체는 나간 것입니다.
- **목록에는 보이는데 연결이 실패함**: 로그를 확인합니다(앱의 로그 버튼, 또는 파일 앱 → AirMirror → `airmirror.log`).
  포트 충돌이면 설정에서 포트를 바꿉니다.
- **화면이 안 나오거나 멈춤**: 디버그 오버레이의 `frames / dropped`를 봅니다. 설정 → 디버그 → *영상 파이프라인 자체 테스트*로
  iPad의 H.264/H.265 디코딩과 회전 처리를 AirPlay 없이 따로 확인할 수 있습니다.
- **암호화 / 프로토콜 오류**: UxPlay README의 "Troubleshooting 6"(feature bit 27, `OLD_PROTOCOL_CLIENT_USER_AGENT_LIST`)과 같은 영역입니다.
- **앱을 백그라운드로 보내면 끊김**: 의도된 동작입니다. iOS가 백그라운드 앱을 멈추기 때문에 앱이 서버를 내렸다가 돌아오면 다시 올립니다.
- **시뮬레이터로 테스트할 때**: macOS의 AirPlay 수신기(시스템 설정 → 일반 → AirDrop 및 연속성 → AirPlay 수신기)가 TCP 7000을 쓰고 있으면 충돌합니다.
  끄거나 포트를 바꿉니다. 그리고 macOS는 **같은 Mac에서 도는 수신기를 화면 미러링 목록에 보여 주지 않으므로**, 미러링 실기 검증은 실제 iPad에서 해야 합니다.

## 지원하지 않는 것
- DRM 콘텐츠(Apple TV 앱 등): UxPlay와 마찬가지로 복호화할 수 없습니다(소리만 나올 수 있음).
- AirPlay 동영상 URL 재생(HLS, 유튜브 앱의 AirPlay 버튼 등): 꺼 두었습니다. 이 경우 오디오만 ALAC로 옵니다.
- 백그라운드 수신.

## 빌드

### GitHub Actions (Mac 없이)
`main`에 푸시하거나 Actions 탭에서 **Build IPA → Run workflow**를 누르면, GitHub의 macOS 러너가 IPA를 만들어
`AirMirror-ipa` 아티팩트로 올립니다. `v0.2.0` 같은 태그를 푸시하면 같은 IPA를 Release에도 붙입니다.

```bash
git tag v0.2.0
```

```bash
git push origin v0.2.0
```

### 로컬 (macOS + Xcode)
필요한 것: Xcode(iOS 18 이상 SDK), [XcodeGen](https://github.com/yonaskolb/XcodeGen), perl(macOS 기본). Homebrew나 autotools는 없어도 됩니다.

```bash
git clone --recurse-submodules --shallow-submodules https://github.com/alexjeon5/ios-airplay-receiver.git
```

```bash
cd ios-airplay-receiver && scripts/build_ipa.sh
```

결과물은 `dist/AirMirror-<버전>.ipa`입니다. 단계별로 실행할 수도 있습니다.

| 스크립트 | 하는 일 |
|---|---|
| `scripts/build_openssl.sh` | OpenSSL 3.5.10 libcrypto → `Frameworks/OpenSSL.xcframework` (iphoneos arm64, simulator arm64+x86_64) |
| `scripts/build_libplist.sh` | libplist 2.8.1 → `Frameworks/libplist.xcframework` (autotools 없이 직접 컴파일) |
| `scripts/prepare_uxplay.sh` | `external/UxPlay/lib`를 `build/uxplay/lib`로 복사하고 `patches/UxPlay/*.patch` 적용 (서브모듈은 건드리지 않음) |
| `xcodegen generate` | `project.yml` → `AirMirror.xcodeproj` (`.pbxproj`는 커밋하지 않음) |
| `scripts/build_ipa.sh` | 위 단계 전체 + `xcodebuild archive`(서명 없음) + `Payload/` zip |
| `tests/run_audio_selftest.sh` | macOS에서 ALAC / AAC-LC / AAC-ELD 디코더 자체 테스트 (`jitter` 인자: 지터 버퍼 시험) |

## 구조

```
external/            git submodules: UxPlay (90adc43), libplist (2.8.1), openssl (3.5.10)
patches/UxPlay/      UxPlay에 적용할 패치 (0001: 오디오 재전송 대기 제한)
project.yml          XcodeGen: UxPlayCore(정적 라이브러리) + AirMirror(앱)
AirMirror/
  Bridge/            ios_raop_callbacks.m   raop_callbacks_t 구현 (C ↔ Objective-C 경계)
                     AMAirPlayServer.m      raop_t / dnssd_t 수명 주기, dns_sd 광고, 연결 감시
                     AMLog.m                앱 내 로그 (링 버퍼 + Documents/airmirror.log)
  Video/             AMVideoRenderer.m      Annex-B → AVCC, 파라미터 세트 변경 감지, AVSampleBufferDisplayLayer
                     AMVideoSelfTest.m      VideoToolbox로 만든 스트림으로 렌더러 검증
  Audio/             AMAudioDecoder.m       AudioConverter (ALAC / AAC-LC / AAC-ELD, 매직 쿠키 직접 생성)
                     AMAudioRenderer.m      AVAudioEngine + 적응형 지터 버퍼
  App/, UI/          SwiftUI (bridging header로 Objective-C 연결)
```

- `UxPlayCore` 타깃은 UxPlay `lib/`(llhttp, playfair, fairplay_v2 포함)와 Apple dns_sd 백엔드(`lib/dns_sd`)만 컴파일합니다.
  `renderers/`, `uxplay.cpp`, 자체 mDNS 구현(`lib/mdnsd`)은 빌드하지 않습니다.
- `raop_rtp_mirror.c`는 콜백에 **Annex-B**(4바이트 start code)를 넘기고, 코덱 패킷(시작·회전·해상도 변경) 다음 프레임 앞에 SPS/PPS(H.265는 VPS/SPS/PPS)를 붙입니다.
  `video_set_codec_and_size`는 세션당 한 번만 불리므로, 렌더러가 스트림 안의 파라미터 세트를 보고 format description을 다시 만듭니다.
- 서비스 광고와 feature 비트는 `uxplay.cpp`의 기본값과 같습니다(H.265는 비트 42, PIN은 비트 27을 함께 켬). 모델은 `AppleTV3,2`로 알립니다.

### 영상 지터 버퍼 (설정 → 영상 → "영상 부드럽게", 기본 켬)
Wi-Fi는 미러링 프레임을 몰아서 보내는 일이 잦습니다. 도착하는 즉시 그리면 멈칫했다가 빨리 감기듯 보입니다.
켜 두면 프레임을 `iPhone 캡처 시각 + offset + 지연` 시각에 표시합니다.
- `offset`은 최근 2~4초 동안 가장 빨리 도착한 프레임의 (도착 시각 − 캡처 시각)입니다. 그래서 두 기기의 시계가 맞을 필요가 없습니다.
- 지연은 80 ms에서 시작합니다. 슬롯보다 늦게 도착한 프레임이 생기면 20 ms씩 늘리고(최대 300 ms), 20초 동안 늦은 프레임이 없으면 10 ms씩 줄입니다.
- 끄면 예전처럼 도착 즉시 표시합니다(지연 최소, 끊김 가능).
- 디버그 오버레이의 `smooth`, `late`, `max gap`, `gaps>100ms`로 상태를 볼 수 있습니다. 로그에는 5초마다 `video 5s:` / `audio 5s:` 요약이 남습니다.

### 오디오 재전송 대기 (`patches/UxPlay/0001`)
UxPlay는 오디오 패킷 하나를 잃어버리면, 재전송이 올 때까지 뒤 패킷을 최대 256개(AAC-ELD 약 2.8초)까지 붙잡아 둡니다.
재전송이 늦으면 소리가 그만큼 멈췄다가 한꺼번에 쏟아집니다. 이 패치는 대기를 24개(약 260 ms)로 줄이고, 그 뒤에는 잃어버린 패킷을 건너뜁니다.

### A/V 동기화와 오디오 버퍼
음성은 **적응형 지터 버퍼**를 거칩니다.
Wi-Fi는 영상과 같은 링크를 쓰는 동안 약 11 ms짜리 AirPlay 오디오 패킷을 몰아서 보내는 일이 잦습니다.

| | 시작 목표 | 최대 | 끊길 때 늘리는 양 | 목표 위 여유분 |
|---|---|---|---|---|
| 미러링 (AAC-ELD) | 100 ms | 300 ms | +40 ms | 60 ms |
| 오디오 전용 (ALAC) | 300 ms | 1000 ms | +100 ms | 500 ms |

- 큐가 비면 재생을 잠깐 멈추고 목표치까지 다시 채운 뒤 재생합니다. 자잘한 끊김이 반복되는 대신 한 번 짧게 멈춥니다. 그리고 목표치를 늘립니다.
- 1분 동안 안정적이면 목표치를 20 ms씩 줄여 지연을 다시 낮춥니다.
- 미러링 중 아무 앱도 소리를 내지 않으면 iPhone은 오디오 패킷을 보내지 않습니다. 0.5초 넘게 패킷이 없다가 다시 오면 끊김이 아니라 재개로 보고, 목표치를 늘리지 않습니다.
- 큐가 "목표 + 여유분"을 넘으면 그 패킷을 버립니다. 미러링 여유분은 60 ms로 작게 잡았습니다. 그래야 오디오 세션을 켜는 동안 쌓인 백로그가 지연으로 계속 남지 않습니다(0.1.3에서는 실제 큐가 목표보다 약 200 ms 많았음). 버리는 일은 시작 직후와 시계 차이 누적 때뿐입니다.
- 재생을 (다시) 시작하기 전에 쌓인 오디오는 목표치만큼만 남기고 오래된 것부터 버립니다.
- 디버그 오버레이의 `buf / target`, `underrun`, `drop`으로 상태를 볼 수 있습니다.
- `tests/run_audio_selftest.sh jitter`는 1.5초마다 180 ms씩 멈추는 Wi-Fi와 2초 무음 구간을 흉내 내 이 동작을 Mac에서 확인합니다.

**A/V 연동**: 미러링 중에는 영상 지연과 오디오 목표 중 큰 값을 양쪽 모두 씁니다. 각자는 자기에게 필요한 값으로 계속 적응하고, 실제 적용은 둘 중 큰 값입니다. 그래서 소리와 화면이 비슷하게 늦어집니다. 두 스트림의 송신 시계를 직접 맞추는 정밀 동기화는 아니어서 수십 ms 차이는 남을 수 있습니다.

**연결 인터페이스**: 서버가 시작될 때 `network interfaces: en0=…` 로그를 남깁니다. UxPlay가 찍는 `Local : fe80::…%N`의 N과 비교하면, iPhone이 일반 Wi-Fi(en0)로 붙었는지 AWDL(awdl0/llw0)로 붙었는지 알 수 있습니다.

## 라이선스와 출처

GPLv3 (`LICENSE`). UxPlay가 GPLv3이므로 이 앱 전체가 GPLv3입니다. 구성 요소별 라이선스와 참고한 프로젝트는 [THIRD_PARTY.md](THIRD_PARTY.md)에 있습니다.
AirPlay, iPhone, iPad는 Apple Inc.의 상표이며, 이 프로젝트는 Apple과 관계가 없습니다.
