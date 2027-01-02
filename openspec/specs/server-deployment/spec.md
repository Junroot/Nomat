# server-deployment Specification

## Purpose

develop 브랜치의 변경이 집에 있는 서버에 안전하게 반영되는 배포 계약을 정의한다. 공개 저장소의 외부 기여 코드가 서버에서 실행되지 않게 하고, 배포가 어떤 버전을 올렸는지와 성공 여부를 CI에서 확실히 알 수 있게 한다.

## Requirements

### Requirement: 배포는 사설망을 거친 인증된 접속으로만 이뤄진다
시스템은 CI가 Tailscale 사설망에 임시로 참여해 서버에 접속하는 방식으로 배포해야(MUST) 한다. CI는 서버의 SSH 호스트 키를 미리 등록된 값과 대조해야(MUST) 한다. 서버에서 CI 작업을 직접 실행하는 러너를 두지 않아야(MUST NOT) 한다.

#### Scenario: develop 푸시로 배포
- **WHEN** `back/**` 또는 `infra/app/**` 변경이 develop에 푸시됨
- **THEN** CI가 사설망으로 맥 미니에 접속해 앱 스택을 배포해야 한다

#### Scenario: 외부 기여자의 PR은 서버에 닿지 않음
- **WHEN** 포크 저장소에서 PR이 열림
- **THEN** 그 PR의 어떤 CI 작업도 사설망에 참여하거나 맥 미니에서 코드를 실행할 수 없어야 한다

#### Scenario: 호스트 키 불일치
- **WHEN** 접속한 서버의 SSH 호스트 키가 등록된 값과 다름
- **THEN** 배포가 명령을 실행하지 않고 실패해야 한다

#### Scenario: CI의 접근 범위 제한
- **WHEN** 배포 중인 CI가 사설망의 다른 기기나 맥 미니의 SSH 이외 포트에 접속을 시도
- **THEN** 접속이 차단되어야 한다

### Requirement: 배포된 이미지는 서버 CPU에서 네이티브로 실행된다
시스템은 백엔드 이미지를 서버 CPU 아키텍처(`linux/arm64`)로 빌드해 배포해야(MUST) 한다.

#### Scenario: 에뮬레이션 없이 실행
- **WHEN** 맥 미니에서 실행 중인 spring-app 이미지의 아키텍처를 검사
- **THEN** `arm64`여야 한다

### Requirement: 인프라 배포는 실행 중인 앱 버전을 바꾸지 않는다
시스템은 앱 코드 변경 없이 인프라 설정만 배포할 때, 현재 실행 중인 백엔드 이미지 버전을 유지해야(MUST) 한다.

#### Scenario: 인프라만 바뀐 푸시
- **WHEN** `infra/app/**`만 바뀐 커밋이 develop에 푸시되어 배포됨
- **THEN** 배포 전후 `GET https://api-dev.nomat.live/info`의 `build.commit`이 같아야 한다

#### Scenario: 백엔드 배포는 해당 커밋의 이미지를 사용
- **WHEN** `back/**` 변경이 develop에 푸시되어 배포됨
- **THEN** 배포 후 `/info`의 `build.commit`이 푸시된 커밋 SHA와 같아야 한다

### Requirement: 배포 결과는 CI에서 성공과 실패로 드러난다
시스템은 새 버전의 컨테이너가 모두 정상 기동하고 공개 주소가 응답할 때만 배포를 성공으로 끝내야(MUST) 한다. 기동에 실패하면 이전 버전으로 되돌리고 CI를 실패로 표시해야(MUST) 한다.

#### Scenario: 기동 실패 시 롤백
- **WHEN** 새 이미지가 헬스체크를 통과하지 못함
- **THEN** 이전 버전이 계속 요청을 처리해야 한다
- **AND** CI 작업이 실패로 끝나야 한다

#### Scenario: 터널을 맺지 못하는 설정으로 배포
- **WHEN** 잘못된 Cloudflare Tunnel 토큰으로 앱 스택을 배포
- **THEN** 이미 연결된 터널이 계속 요청을 처리해야 한다
- **AND** 배포가 실패로 끝나야 한다

#### Scenario: 서비스는 떴지만 공개 주소가 응답하지 않음
- **WHEN** 모든 컨테이너가 정상인데 `GET https://api-dev.nomat.live/info`가 제한 시간 안에 성공하지 못함
- **THEN** 배포가 실패로 끝나고 공개 주소가 원인임을 출력해야 한다

#### Scenario: 두 배포가 겹치는 경우
- **WHEN** 백엔드와 인프라를 함께 바꾼 커밋이 푸시되어 두 배포가 동시에 시작됨
- **THEN** 배포가 하나씩 차례로 실행되어야 한다
- **AND** 끝난 뒤 실행 중인 백엔드는 푸시된 커밋의 이미지여야 한다
