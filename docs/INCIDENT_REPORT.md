# Incident Report: FormFlow

_Sections 1-5 are the mandatory report. Complete them after your deployment is verified, a failure has occurred (injected or real), and you have fixed it. The appendix records build-phase errors met while provisioning and is supporting evidence only._

**Date / time (UTC):**
**Failure injected or found:**

## 1. Symptom
What did you observe, and how did you observe it? Include command output, logs or an error screenshot.

## 2. Investigation trail
List each check in the order you did it and what it ruled in or out.

| Order | What I checked (command / place) | Result | What it ruled in or out |
|---|---|---|---|
| 1 | | | |
| 2 | | | |
| 3 | | | |

## 3. Root cause
One or two sentences.

## 4. Fix
What you changed, with before/after proof it works (command output, screenshots, `deployments.log` lines).

## 5. Design reflection
One paragraph. Did your Phase 0 design (tier boundaries, SHA tagging, health gate, secrets plan) make this failure more or less likely to happen, or harder or easier to catch? What would you change about the **design**, not just the fix?

---

## Appendix: build-phase issues log (provisioning the AWS VM)
These happened before the application was deployed. Each was traced from the exact error message; screenshots of each error and its fix can be added to `docs/screenshots/`.

| # | Symptom (command and error) | Investigation | Root cause | Fix |
|---|---|---|---|---|
| 1 | `./deploy/provision-aws.sh` and `chmod`: "No such file or directory" for `deploy/` | Ran `pwd` and `ls` to see where the terminal was | The terminal was not in the project root, or the folder structure was lost when files were downloaded one by one | Moved into the project root; used the zipped project with folders intact |
| 2 | `InvalidClientTokenId` on `GetCallerIdentity` | Checked which credentials the CLI was using | AWS did not recognise the access key (wrong, expired or overridden by stale environment variables) | Re-ran `aws configure` with a valid key; confirmed with `aws sts get-caller-identity` |
| 3 | `UnauthorizedOperation` on `DescribeVpcs`: explicit deny in a service control policy | Read the error: the deny came from the AWS Organization, not the user's own permissions | A lab-account organisation policy blocks that action (and possibly regions) | [Fill in: tested other regions with `REGION=` / asked the lab administrator] |
| 4 | `ParameterNotFound` on `GetParameter` (Ubuntu image lookup) | Worked out which lookup failed, then compared the name the script sent with the name AWS received | Two causes: Git Bash rewrote the `/aws/service/...` name into a Windows path, and the Ubuntu 22.04 "current" image entry has been reported as removed | Switched to Ubuntu 24.04, added an EC2 image-catalogue fallback, moved the lookup to the start, disabled Git Bash path rewriting |
| 5 | `ParamValidation`: unable to load `file:///tmp/tmp.XXXX` for `--user-data` | `ParamValidation` means the CLI rejected the command before contacting AWS; the file had just been created by the script | The Windows AWS CLI could not see Git Bash's `/tmp` | First-boot script is now passed as a string, not a temp file |
| 6 | `InvalidBlockDeviceMapping`: invalid device name `C:/Program Files/Git/dev/sda1` | The script asked for `/dev/sda1`; the error shows a Windows path that was never written | Git Bash rewrote the argument before AWS saw it | `MSYS_NO_PATHCONV=1` set in the scripts |

**Reflection on the provisioning design:** the failures were cheap because the script looks things up before creating anything and, after the fix, deletes whatever it created when a step fails. The lesson for the design is to state the supported shell (WSL or Git Bash) in the README and test provisioning there from the start, since three of the six errors came from the Windows shell environment rather than from AWS.
