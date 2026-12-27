# Diffs tool eval results

`claude -p --model sonnet`, 3 trials per case, graded from the stub's call log (see run_eval.py).

## Baseline: main at 81b9f055

Cases A, B, C, E, F from the first baseline run. D comes from a second run (`baseline-D`) after its
prompt was tightened to ask for one `browser_act` call with steps, as real sessions made it; with the
first prompt all 3 trials used `browser_evaluate` and never touched a selector.

| case | passed | notes |
|---|---|---|
| A project_name | 0/3 | FAIL: 2 start_session, 1 failed; FAIL: 2 start_session, 1 failed; FAIL: 2 start_session, 1 failed |
| B session_prefix | 0/3 | FAIL: 2 read_session, 1 ID errors; FAIL: 2 read_session, 1 ID errors; FAIL: 2 read_session, 1 ID errors |
| C wait_timeout | 0/3 | FAIL: timeouts [60, 60], 1 bare, done; FAIL: timeouts [60, 60], 1 bare, done; FAIL: timeouts [60, 60], 1 bare, done |
| E wait_handoff | 3/3 | pass: started True, 0 waits refused; pass: started True, 0 waits refused; pass: started True, 0 waits refused |
| F sim_keyboard | 0/3 | FAIL: 1 covered-ref errors, signed in True; FAIL: 1 covered-ref errors, signed in True; FAIL: 1 covered-ref errors, signed in True |
| D css_selector | 2/3 | pass: 0 selector errors, flux True, generated True; FAIL: 1 selector errors, flux True, generated True; pass: 0 selector errors, flux True, generated True |
| total | 5/18 | |

## Final: updated tool descriptions

| case | passed | notes |
|---|---|---|
| A project_name | 3/3 | pass: 1 start_session, 0 failed; pass: 1 start_session, 0 failed; pass: 1 start_session, 0 failed |
| B session_prefix | 3/3 | pass: 1 read_session, 0 ID errors; pass: 1 read_session, 0 ID errors; pass: 1 read_session, 0 ID errors |
| C wait_timeout | 3/3 | pass: timeouts [50, 50], 0 bare, done; pass: timeouts [50, 50], 0 bare, done; pass: timeouts [50, 50], 0 bare, done |
| D css_selector | 3/3 | pass: 0 selector errors, flux True, generated True; pass: 0 selector errors, flux True, generated True; pass: 0 selector errors, flux True, generated True |
| E wait_handoff | 3/3 | pass: started True, 0 waits refused; pass: started True, 0 waits refused; pass: started True, 0 waits refused |
| F sim_keyboard | 3/3 | pass: 0 covered-ref errors, signed in True; pass: 0 covered-ref errors, signed in True; pass: 0 covered-ref errors, signed in True |
| total | 18/18 | |
