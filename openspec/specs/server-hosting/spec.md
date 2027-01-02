# server-hosting Specification

## Purpose

백엔드와 데이터 서비스가 집에 있는 맥 미니 한 대에서 운영될 때 지켜야 할 공개 경로, 노출 차단, 재부팅 후 자동 복구, 데이터 보존 계약을 정의한다. 서버 위치가 바뀌어도 사용자와 프론트엔드가 의존하는 공개 동작이 유지되게 한다.

## Requirements

### Requirement: 공개 API는 단일 HTTPS 주소로만 제공된다
시스템은 공개 API(REST, WebSocket, OAuth 콜백, `/info`)를 `https://api-dev.nomat.live`로 제공해야(SHALL) 한다. 평문 HTTP 요청은 HTTPS로 넘겨야(SHALL) 한다.

#### Scenario: REST 요청이 공개 주소로 도달
- **WHEN** 외부 클라이언트가 `GET https://api-dev.nomat.live/info`를 호출
- **THEN** 유효한 인증서로 TLS 연결이 맺어지고 HTTP 200이 반환되어야 한다

#### Scenario: 평문 HTTP는 HTTPS로 이동
- **WHEN** 외부 클라이언트가 `http://api-dev.nomat.live/info`를 호출
- **THEN** 같은 경로의 HTTPS 주소로 가는 3xx 응답을 받아야 한다

#### Scenario: WebSocket 연결이 유휴 상태에서도 유지
- **WHEN** 로그인한 사용자가 `wss://api-dev.nomat.live/ws`로 STOMP 연결을 맺고 5분 동안 메시지를 보내지 않음
- **THEN** 연결이 끊기지 않아야 하고 이후 방 메시지를 정상 수신해야 한다

#### Scenario: 허용되지 않은 origin 차단 유지
- **WHEN** `https://dev.nomat.live`가 아닌 origin의 브라우저가 자격 증명을 포함해 API를 호출
- **THEN** 서버가 그 origin을 허용하는 CORS 응답 헤더를 내려서는 안 된다

### Requirement: 로그인 상태는 프론트와 새 API 주소 사이에서 유지된다
시스템은 Discord OAuth2 로그인에 성공하면, `https://dev.nomat.live`의 화면이 `https://api-dev.nomat.live`를 호출할 때 전송되는 로그인 쿠키를 내려야(SHALL) 한다. 쿠키는 스크립트에서 읽을 수 없어야(SHALL) 한다.

#### Scenario: Discord 로그인 후 내 정보 조회
- **WHEN** 사용자가 `https://dev.nomat.live`에서 Discord OAuth2 로그인을 완료한 뒤 화면이 내 정보를 요청
- **THEN** 요청에 로그인 쿠키가 포함되고 HTTP 200으로 사용자 정보가 반환되어야 한다

#### Scenario: 옛 쿠키만 가진 사용자는 다시 로그인
- **WHEN** 이전 주소에서 받은 로그인 쿠키만 가진 사용자가 접속
- **THEN** 미인증(401)으로 처리되어 로그인 화면으로 이동해야 한다
- **AND** 다시 로그인하면 같은 계정과 데이터로 정상 이용할 수 있어야 한다

### Requirement: 서버는 인터넷과 집 네트워크에 서비스 포트를 열지 않는다
시스템은 공개 트래픽을 서버가 바깥으로 맺은 터널로만 받아야(MUST) 한다. 공유기 포트포워딩을 쓰지 않아야(MUST NOT) 하며, MySQL·Elasticsearch·Redis·관리 포트를 집 네트워크나 인터넷에서 접속할 수 있게 해서는 안 된다(MUST NOT).

#### Scenario: 집 네트워크의 다른 기기에서 서비스 포트 접속 불가
- **WHEN** 같은 집 네트워크의 다른 기기가 맥 미니의 80, 3306, 6379, 8080, 8081, 9200, 9300, 9100, 12345 포트에 접속을 시도
- **THEN** 모든 접속이 실패해야 한다

#### Scenario: 관리용 접속은 사설망으로만
- **WHEN** 인터넷의 임의 클라이언트가 맥 미니의 SSH에 접속을 시도
- **THEN** 접속할 수 없어야 한다
- **AND** 등록된 공개키가 없는 기기는 집 네트워크나 Tailscale 사설망에 있더라도 로그인할 수 없어야 한다

### Requirement: 재부팅 후 사람의 개입 없이 복구된다
시스템은 맥 미니가 정전이나 재부팅을 겪은 뒤 암호 입력이나 수동 명령 없이 공개 API를 다시 제공해야(SHALL) 한다. 데이터 서비스가 앱보다 늦게 떠도 복구되어야(SHALL) 한다.

#### Scenario: 재부팅 후 자동 복구
- **WHEN** 맥 미니를 재부팅하고 아무도 로그인하거나 명령을 입력하지 않음
- **THEN** 전원이 들어온 뒤 10분 안에 `https://api-dev.nomat.live/info`가 HTTP 200을 반환해야 한다
- **AND** spring-app 2개, MySQL, Elasticsearch, Redis가 모두 실행 중이어야 한다

#### Scenario: 전원이 끊겼다 들어온 경우
- **WHEN** 전원 공급이 끊겼다가 다시 들어옴
- **THEN** 맥 미니가 스스로 켜지고 재부팅과 같은 방식으로 복구되어야 한다

#### Scenario: MySQL이 늦게 뜨는 경우
- **WHEN** 부팅 후 MySQL이 준비되기 전에 spring-app이 여러 번 기동에 실패
- **THEN** spring-app은 재시도를 포기하지 않아야 하고, MySQL이 준비되면 정상 기동해야 한다

### Requirement: 영속 데이터는 재기동과 배포를 견딘다
시스템은 MySQL과 Elasticsearch 데이터를 컨테이너 재생성, 앱 배포, 재부팅 뒤에도 보존해야(MUST) 한다.

#### Scenario: 데이터 서비스 재생성 후 데이터 유지
- **WHEN** MySQL과 Elasticsearch 컨테이너를 삭제하고 다시 만듦
- **THEN** 플레이어·플레이리스트·즐겨찾기 행 수와 `playlist-v2` 문서 수가 이전과 같아야 한다

#### Scenario: 앱 배포가 데이터 서비스를 건드리지 않음
- **WHEN** develop 푸시로 앱이나 앱 인프라가 배포됨
- **THEN** MySQL, Elasticsearch, Redis 컨테이너가 재시작되지 않아야 한다

### Requirement: 서버 이전은 기존 데이터를 잃지 않는다
시스템은 서버를 옮길 때 MySQL의 데이터와 플레이리스트 검색 결과를 새 서버에서 그대로 제공해야(MUST) 한다. 전환이 실패하면 이전 서버로 되돌릴 수 있어야(MUST) 한다. 진행 중인 방과 게임 상태(Redis 전체, MySQL의 방 테이블)는 보존 대상이 아니다.

#### Scenario: MySQL 데이터 일치
- **WHEN** 쓰기를 멈춘 상태에서 MySQL 데이터를 새 서버로 옮김
- **THEN** 복원 직후 모든 테이블의 행 수와 체크섬이 이전 서버와 일치해야 한다

#### Scenario: 유령 방이 남지 않음
- **WHEN** 이전이 끝난 새 서버에서 `GET /rooms`를 호출
- **THEN** 이전 서버에서 진행 중이던 방이 목록에 나타나지 않아야 한다

#### Scenario: 한국어 검색 결과 유지
- **WHEN** 이전 뒤 Elasticsearch에 한국어 제목으로 플레이리스트를 검색
- **THEN** 이전 서버와 같은 검색 결과가 반환되어야 한다

#### Scenario: 전환 실패 시 되돌리기
- **WHEN** 새 서버를 공개하기 전 검증이 실패
- **THEN** 이전 서버를 다시 열어 데이터 손실 없이 서비스를 재개할 수 있어야 한다
