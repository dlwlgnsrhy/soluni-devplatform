# 새 트랙 추가 방법

이 문서는 소유자의 지시에 따라 AI 에이전트가 작성했습니다.

`career` 파일럿 측정 결과를 확인한 뒤 다른 트랙을 추가할 때 이 템플릿을 사용합니다.

## 방법 1: Makefile 사용

```bash
make track TRACK=bids CPU=2 MEM=3Gi
```

`CPU`와 `MEM`을 생략하면 `Makefile`의 기본값(`CPU=2`, `MEM=3Gi`)이 들어갑니다.
위 명령은 `tracks/bids/namespace.yaml` 파일을 생성하고 클러스터에 적용합니다.

## 방법 2: envsubst 직접 실행

```bash
mkdir -p tracks/bids
TRACK=bids CPU=2 MEM=3Gi envsubst '${TRACK} ${CPU} ${MEM}' \
  < tracks/_template/namespace.yaml \
  > tracks/bids/namespace.yaml
kubectl apply -f tracks/bids/namespace.yaml
```

## 참고

- 템플릿은 `requests`와 `limits`에 같은 `CPU`, `MEM` 값을 넣습니다.
- 버스트 여유가 필요하면 생성된 `tracks/<트랙>/namespace.yaml`의 `limits.cpu`, `limits.memory` 값을 직접 조정합니다.
- 모든 트랙의 `requests.cpu` 합계가 Mac 전체 코어(10코어)를 넘지 않도록 배분합니다.
