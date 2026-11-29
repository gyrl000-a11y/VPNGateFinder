"""단위 테스트 로그에서 '실패한 테스트가 모두 나중 회차에서 통과했는지' 확인한다.

xcodebuild -retry-tests-on-failure 로 돌렸을 때, 시간 초과로 테스트 프로세스가 다시 시작되면
재시도에서 통과해도 TEST EXECUTE FAILED 로 끝난다. 이 경우만 성공(종료 코드 0)으로 본다.
"""
import re
import sys

log = open(sys.argv[1], encoding="utf-8", errors="replace").read()
pat = re.compile(r"Test Case '-\[(\S+) (\w+)\]' (passed|failed|skipped) \(")
last = {}
failed_once = set()
for m in pat.finditer(log):
    name = m.group(1) + "." + m.group(2)
    last[name] = m.group(3)
    if m.group(3) == "failed":
        failed_once.add(name)

if not last:
    print("테스트 결과를 찾지 못함")
    sys.exit(1)
still = sorted(n for n, r in last.items() if r not in ("passed", "skipped"))
if still:
    print("재시도 후에도 실패:", ", ".join(still))
    sys.exit(1)
# 시작했는데 끝나지 않은 테스트(충돌)도 실패로 봄
started = set(m.group(1) + "." + m.group(2) for m in re.finditer(r"Test Case '-\[(\S+) (\w+)\]' started", log))
unfinished = sorted(started - set(last))
if unfinished:
    print("끝나지 않은 테스트:", ", ".join(unfinished))
    sys.exit(1)
print(f"모든 테스트 통과 ({len(last)}개). 재시도로 통과한 테스트: {', '.join(sorted(failed_once)) or '없음'}")
