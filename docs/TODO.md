# 할 일

## App Store 1.0 승인 후

macOS 1.0 (1)은 2026-12-06에 심사 제출했고, 같은 날 확인한 상태는 `Waiting for Review`였다.
승인 결과는 App Store Connect의 App Review 화면이나 Apple 메일로 확인한다.

- [ ] GitHub 배포본을 `v1.0.1`로 갱신
  - 현재 GitHub `v1.0`은 이전 번들 ID(`local.focusbox.app`) 빌드라 메뉴 사용 방법과 첫 실행 안내 창이 없다.
  - `FocusBox.app/Contents/Info.plist`의 버전을 `1.0.1`로 올리고 빌드 번호도 올린다.
  - Developer ID로 서명하고 `notarytool`(키체인 프로필 `focusbox-notary`)로 공증한 뒤 staple한다.
  - 게시 전 확인을 받고 GitHub 릴리스를 만든다.
  - 번들 ID가 바뀌므로 이전 버전 사용자의 블러 농도 설정은 기본값으로 돌아간다고 릴리스 노트에 적는다.
- [ ] 내 Mac의 `/Applications/FocusBox.app`(예전 설치본, 1.5)을 종료하고 휴지통으로 옮긴 뒤 App Store에서 설치
- [ ] (선택) `README.md`에 App Store 링크 추가

## 참고

- 중국 본토는 판매 지역에서 제외했다. 추가하려면 보안 평가 보고서와 AIGC 신고를 먼저 해결해야 한다.
- 스크린샷에 Apache Kafka 문서 내용이 보인다. 이 때문에 거절되면 직접 만든 예시 문서로 다시 찍는다.
