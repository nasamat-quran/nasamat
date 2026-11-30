# Advanced services — development snapshot

Not a final release. Do not merge or deploy this branch yet.

## Applied separately
The supervisor session fix was applied and verified on project tamnnclyjiihzggvzldt. Existing credentials were preserved. Transactional tests covered main login, secondary supervisor login and logout, then rolled back.

## Draft implementation
Central daily draws with an immutable date key, server randomness, published-question matching, prior-winner filtering and reproducible selection. Control dashboard, central prize records, participant support, internal snapshots, phone-verified account recovery, approved-artwork winner cards, and existing-identity PWA improvements.

## Verification performed
JavaScript syntax checks. Database definitions compile in a rolled-back transaction. Transactional integration assertions passed for eligible/incorrect/forged question answers, one draw per date, role checks for prizes, support privacy, backup contents and rejection of unverified recovery. No test records were committed.

## Not complete
- No central-services migration or cron schedule has been applied.
- No browser end-to-end validation of the draft interfaces.
- Phone authentication/SMS disabled at last check; no OTP delivery test.
- Authenticated recovery and alias-backed submissions need additional integration tests.
- Full legacy supervisor permission review remains pending.
- Scheduled questions/settings were absent from the original server at the last inspection.
- Push delivery when the app is closed, external backups/disaster recovery, real iOS/Android installation, and load/concurrency tests remain pending.
- Internal snapshots alone are not disaster-recovery backups.
- Current daily draw implementation supports published MCQ questions; reserve questions and other types need explicit coverage before launch.

## Access blocker
On 2026-11-30 the Supabase connection stopped exposing project tamnnclyjiihzggvzldt and exposed a different project tzookygckfwjlvmgfeba. The live website still references the original project. No changes were made to the new project.

## Concurrent changes
Main advanced to c64f4ba6c4cfa0428314fe4cc35ab268b372f203 while work was in progress. This draft is based on 8d168679f600a72ccde4d6e2fa871cd71c9bc872. Reconcile newer changes before merging; preserve the approved original image and all existing user data.
