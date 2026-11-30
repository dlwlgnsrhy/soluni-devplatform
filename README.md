# soluni-devplatform

> 이 저장소의 모든 설정 파일, 스크립트, 문서는 소유자의 지시에 따라 AI 에이전트가 작성했습니다.

한 대의 Mac에서 여러 회사 트랙의 코딩 에이전트 세션을 동시에 돌릴 때 생기는 자원 독점과 포트 충돌을 줄이기 위한 로컬 개발 플랫폼(k3d)입니다.

---

## 왜 만드는가

### 1. 장비와 작업 환경

- 장비: Apple M1 Pro Mac 1대 (10코어, 32GB 메모리)
- 작업 방식: 9개 회사 트랙의 코딩 에이전트 세션을 동시에 실행함.

### 2. 2026-11-23 사고

- 2026-11-23에 한 프로젝트의 테스트 서버 6개가 종료되지 않고 계속 실행됨.
- 이 6개 프로세스가 2일 18시간(66시간) 동안 10코어 중 약 7코어를 점유함.
- 아무도 이를 발견해 끄지 못했다. 규칙("테스트가 띄운 서버는 테스트가 끈다")은 있었지만 강제하는 장치가 없었다.

### 3. 수동 포트 분배표의 한계

현재는 트랙마다 포트를 사람이 직접 나누어 쓰고 있습니다.

| 트랙 / 서비스 | 할당된 포트 |
| --- | --- |
| bids | 7000-7399 |
| platform | 8100-8199 |
| secure | 8200-8299 |
| b2c | 8300-8399 |
| brand web | 8400-8499 |
| client-a | 8500-8599 |
| client-b | 8600-8699 |
| client-c | 3077, 8700-8799 |
| tower | 3300 |
| Docker Postgres | 5432 |

포트 번호를 수동으로 관리하면 에이전트가 범위를 벗어나거나 이전 프로세스가 포트를 잡고 있어 충돌이 반복됩니다.

### 4. 결정

- Docker 안에서 돌아가는 로컬 Kubernetes(`k3d` / `k3s`)를 개발 플랫폼으로 도입합니다.
- 처음부터 9개 트랙을 모두 옮기지 않고, **`career` 네임스페이스 1개만 파일럿**으로 운영합니다.
- 나머지 트랙은 도입 전/후 측정 결과를 비교해 실제 효과가 확인된 뒤에만 추가합니다.

---

## 각 Kubernetes 오브젝트가 해결하는 문제

| 오브젝트 | 해결하는 문제 |
| --- | --- |
| `ResourceQuota` | 트랙(네임스페이스)별 CPU, 메모리, 파드 수, Job 수의 총량을 제한합니다. 한 트랙이 Mac 코어를 7개씩 독점하는 사고를 원천 차단합니다. |
| `LimitRange` | 컨테이너 정의에 리소스 요청/상한을 빠뜨려도 기본값(100m/128Mi 요청, 500m/512Mi 상한)과 최대치(2 CPU/2Gi)를 자동 적용합니다. |
| `Job` + `ttlSecondsAfterFinished` + `activeDeadlineSeconds` | 테스트 서버와 테스트 명령을 한 파드로 묶어 실행합니다. 최대 30분(`1800s`)이 지나면 강제 종료하고, 종료 후 5분(`300s`) 뒤 리소스를 자동 삭제해 좀비 테스트 서버를 없앱니다. |
| `Service` 이름 | 수동 포트 표 대신 네임스페이스 내부 DNS 이름(예: `http://api.career.svc.cluster.local:8080`)으로 통신합니다. 트랙마다 같은 내부 포트를 써도 충돌하지 않습니다. |
| `PriorityClass` | 여러 트랙으로 확장할 때 작업의 우선순위를 정해 대기열(큐잉)과 선점 순서를 제어합니다. 급한 트랙 작업이 낮은 우선순위 테스트에 밀리지 않게 합니다. |

---

## 검토한 대안과 부족했던 이유

### 1. 규칙(문서/프롬프트 지침)만 두기

- 에이전트나 사람에게 "테스트가 끝나면 서버를 끄고 지정된 포트만 쓰라"고 지시하는 방식입니다.
- 프로세스가 비정상 종료되거나 세션이 끊기면 규칙이 지켜지지 않으며, 강제 회수 수단이 없습니다.
- 2026-11-23의 66시간 코어 점유 사고가 규칙만으로는 부족하다는 증거입니다.

### 2. Docker Compose + `cpus` 제한

- 컨테이너 단위로 `cpus`와 메모리 상한을 걸 수는 있습니다.
- 하지만 트랙 전체의 총합 쿼터, 최대 실행 시간 강제(`activeDeadlineSeconds`), 종료 후 자동 정리(`ttlSecondsAfterFinished`), 우선순위 대기열(`PriorityClass`)을 일관되게 제공하지 못합니다.
- 호스트 포트 매핑을 계속 수동으로 나눠야 하므로 포트 표 관리 문제가 그대로 남습니다.

---

## 도입 전/후 측정 항목

[scripts/measure.sh](scripts/measure.sh)는 macOS 기본 명령(`ps`, `lsof -nP -iTCP -sTCP:LISTEN`, `vm_stat`, `top -l 1`)만 사용해 `sudo` 없이 읽기 전용으로 상태를 수집하고 JSON 한 줄로 출력합니다.

도입 전(현재 호스트 직접 실행)과 도입 후(`career` 파일럿 실행)에 다음 항목을 비교합니다.

1. **2시간 이상 실행 중인 장기 개발 서버 수**: `node`, `vite`, `next`, `java`/`gradle` `bootRun`, `python` `uvicorn`/`flask`, `go run` 프로세스 개수, CPU%, 리스닝 포트
2. **수동 포트 대역의 중복 리스너 수**: 위 포트 표 대역에서 같은 포트를 여러 PID가 동시에 열고 있는 건수 및 트랙별 리스너 수
3. **프로세스 그룹(PGID)별 총 CPU 사용률**: 어떤 작업 묶음이 CPU를 얼마나 쓰는지 상위 10개 그룹과 전체 합계
4. **Docker/k3d VM 메모리 사용량**: k3d 도입으로 늘어나는 VM 메모리(RSS MB)와 호스트 메모리(`vm_stat`) 변화

측정 예시:

```bash
make measure >> measurements.jsonl
```

---

## 한계

- 이 구성은 **로컬 개발 및 테스트 전용 플랫폼**입니다. 프로덕션 트래픽을 받는 용도가 아닙니다.
- 단일 서버 노드(`servers: 1`, `agents: 0`)이며 Traefik과 로드밸런서를 껐으므로 고가용성(HA)이나 외부 공개 기능이 없습니다.
- API 서버와 로컬 레지스트리는 `127.0.0.1`에만 바인딩됩니다.
- Docker/k3d VM 자체가 메모리를 일정량 점유합니다. 측정 결과에서 VM 메모리 부담이 자원 격리 이득보다 크면 다른 트랙으로 확장하지 않습니다.

---

## 파일 구조 및 사용법

- [cluster/k3d.yaml](cluster/k3d.yaml): 단일 노드, Traefik 비활성화, 로컬 레지스트리, `127.0.0.1` 전용 API 설정
- [tracks/career/namespace.yaml](tracks/career/namespace.yaml): `career` 파일럿 트랙의 Namespace, ResourceQuota, LimitRange
- [tracks/_template/namespace.yaml](tracks/_template/namespace.yaml): 새 트랙 추가용 `envsubst` 템플릿 ([사용 안내](tracks/_template/README.md))
- [jobs/test-server-job.yaml](jobs/test-server-job.yaml): TTL(300초)과 최대 실행 시간(1800초)이 걸린 테스트 서버 Job 템플릿
- [scripts/measure.sh](scripts/measure.sh): 도입 전/후 비교용 읽기 전용 macOS 측정 스크립트
- [Makefile](Makefile): `up`, `down`, `track`, `job`, `measure` 명령 모음

```bash
# 1. 클러스터 생성 및 career 파일럿 적용
make up

# 2. 현재 Mac 상태 측정 (JSON 한 줄 출력)
make measure

# 3. 테스트 서버 Job 실행 예시
make job TRACK=career JOB_NAME=career-smoke IMAGE=alpine:3.20

# 4. 측정 검증 후 새 트랙 추가 예시
make track TRACK=bids CPU=2 MEM=3Gi

# 5. 클러스터 삭제
make down
```
