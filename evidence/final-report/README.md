# Evidence for CSS4005_Final_Report

cli/ contains raw read-only AWS CLI and kubectl text outputs with commands/timestamps. These are not screenshots. Generated terminal cards are not presented as screenshots.

architecture-diagram.png is an architecture illustration based on live observations; it is not a screenshot.

Verified 11 Dec 2026: app Deployment 2/2 in namespace internship-offers, HPA 2%/60%, two healthy ALB targets, ConfigMap APP_OWNER Akim Shakirov (S23070455), AUTO_CREATE_SCHEMA=false. The raw 08:47 /readyz sample returned 2 HTTP 200 and 3 HTTP 503; a later corrected PowerShell capture (Screenshot_2) returned 5/5 HTTP 200 in about 0.18 to 0.28 seconds. This is not a sustained readiness test. NAT TCP/80 is closed; EKS public API CIDR is 178.88.24.205/32. The $15 Budget thresholds exist; SNS email confirmation is pending. NAT root EBS is unencrypted.

Screenshot_2.png through Screenshot_12.png and the selected new captures Screenshot_1.png, Screenshot_13.png through Screenshot_18.png, Screenshot_21.png through Screenshot_25.png, and Screenshot_28.png through Screenshot_34.png are genuine user-captured AWS Console or terminal evidence and are embedded in CSS4005_Final_Report_v3.docx and REPORT.md. The newly supplied Screenshot_1 is an AWS route-table inventory; the older assistant-created terminal capture with that filename is not included. Screenshots 19-20 (stale CPU alarms) and 26-27 (failed/noisy IAM commands) were omitted. The architecture diagram is an illustration, not a screenshot. No Secret values were queried.
