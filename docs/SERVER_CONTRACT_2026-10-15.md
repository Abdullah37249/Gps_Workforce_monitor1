# Server contract excerpts (from Work-Force, server code, 2026-10-15). All paths under /api/v1/mobile.

## Common errors (MobileAuthGuard, in order)
426 APP_UPDATE_REQUIRED {storeUrl, minimumBuild} (also on sign-in) · 401 TOKEN_INVALID · send-only pass (signed-out device, flush_until > now, @FlushAllowed routes) · 401 SIGNED_IN_ELSEWHERE · 401 APP_ACCESS_OFF {offAt} (timekeeper source, mid-session) · 401 DEVICE_REVOKED · 401 TOKEN_REVOKED · 403 EMPLOYEE_INACTIVE (self) · 403 APP_ACCESS_OFF (app disabled on the employee) · 403 TENANT_DEACTIVATED · 423 ACCOUNT_FROZEN · 409 CONSENT_REQUIRED.
400 VALIDATION_FAILED {message, fields[{path,message}]} · 404 NOT_FOUND · 409 AFTER_SIGN_OUT (send-only pass, record after sign-out cutoff).
EMPLOYEE_INACTIVE: 403 = the signed-in employee (stop, sign out). 409 = this action refused (maybe about another person) — show message, keep running. PERSON_INACTIVE (409) coming on timekeeper routes.
On 401 APP_ACCESS_OFF mid-session: run the send-only pass (flush), then wipe.

## Clock-in POST /attendance/clock-in
Body: clientRef, at, tz (required); tzOffsetMin, locationId, visitId, selfieFileId, batteryPct, offline, selfieTaken, evidence+evidenceHash (both or none), location{lat,lng,accuracyM,mock,provider,satellites}|null,
**checks** (phone tests) — send `checks: {root: bool, emulator: bool, clone: bool, androidSdk: int, mock: bool, satellites: int, accuracyM: number}` (only the tests sent are judged).
Reply: {id, sessionId, duplicate, geo, flags?[selfie_missing, place_not_picked, future_time], evidence?{chain, problems[]}, overtime?, checks?[{check, passed, severity, blocking:false, message, exemptUntil?}]}.
Errors (online): 409 ALREADY_CLOCKED_IN, TIMEZONE_NOT_ALLOWED{allowed[]}, SELFIE_REQUIRED, PLACE_REQUIRED, GEOFENCE_REFUSED{geo} (reason OUTSIDE|NOT_ALLOCATED_HERE|NO_ALLOCATION|WEAK_GPS|MOCK_LOCATION|EVENT_NOT_ALLOWED), 400 selfieFileId, 409 APP_DISABLED, 409 AFTER_SIGN_OUT, 423.
Integrity severity: root/emulator/clone fail → high (+ manager alert once/employee/day); mock → medium; weak_gps, old_android (SDK<31) → low. blocking always false.

## Clock-out POST /attendance/clock-out
Clock-in fields + location optional, sessionId, reason (required: user|shift_end|overtime_end|location_off|midnight|stale_session|admin_signout|app_data_cleared|permission_revoked|auto_time_off), distanceKm, earlyOut{minutesEarly, reasonCode≤40, reasonText≤200}, **checks** as clock-in.
Reply + earlyExit?{id, code, minutesEarly, status pending|noted, needsApproval}. Errors 409 NOT_CLOCKED_IN (online), 400 selfieFileId, 409 AFTER_SIGN_OUT.

## Heartbeat POST /heartbeat
Reply {serverTime, commands:[{type}] incl. {type:'SEND_LOGS', requestId}, unreadNotifications, unreadChats, overtime?}. Commands: SIGN_OUT, WIPE, RELOAD_CONFIG, UPDATE_APP, SEND_LOGS. Send-only pass reply: {serverTime, sendOnly:true, signedOutAt, commands:[]}.
Until push exists: also heartbeat on EVERY app resume even when not clocked in (commands + inbox badge).

## Phone logs
SEND_LOGS → POST /device/logs?requestId=<uuid>, multipart field `file` = gzip ≤ 5 MB, personal data masked. Reply {ok, duplicate}. 404 unknown request, 409 LOG_REQUEST_EXPIRED (7 days), 400 file (not gzip / too big).

## Device health POST /device/health
clientRef, at (req); androidSdk, osVersion, brand, model, appBuild, freeStorageMb, batterySaver, batteryOptExempt, permissions{location, backgroundLocation, preciseLocation, camera, notifications, exactAlarm}, keepRunningConfirmed, lastSyncAt, pending{points, events, attendance, files}, clockOffsetMs, checks[≤30]{key, ok|null, observed}. Reply {grade red|amber|ok, reasons[], checks[], duplicate}.

## Today from the server
"Today" = heartbeat serverTime in /config company.timezone.
GET /me/shift (ETag/304) → {week[7 Mon..Sun]{date, kind, start, end, spansMidnight, fromRoster, today, holiday, leave{part,type}|null, ramadanMinutes}, graceMinutes, clockIn{minutesBeforeShift, allowAfterShiftStartMinutes}, rules{late, earlyExit, overtime}, overtime{eligible, enabled, dailyCapMinutes, weeklyCapMinutes, monthlyCapMinutes, needsApproval, overCapNeedsApproval}, breaks[{name, minutes, paid, start, end}], maxBreaksPerDay}.
GET /me/day/:date → day totals + clockSessions[] {id, open, overtime, in{at, local, source, location, inside, offline, sentAt}, out{… reason, reasonLabel}|null, breaks[], breakMinutes, workedMinutes}.
GET /attendance/status?clientRefs=a,b (1–50) → per ref {clientRef, stored, accepted, counted, flags[], refusedBy[], message}; flags selfie_missing, selfie_sent_later, outside_fence, mock_location, offline, corrected, chain_broken, clock_tamper, place_not_picked; not received → message 'Not received by the server yet'.
GET /attendance/history items include sessionCount, autoClockOuts.

## Help Desk
GET /helpdesk/home → {today, counts, identity, acceptStep, features{sla, customFields, assets, fieldJobs}, fields[], teams, leads, lists{…}}.

## Photo routes (binary, Bearer)
GET /field-ops/visits/:id/photos/:fileId (own visits) · GET /timekeeper/wagers/requests/:id/photo · GET /timekeeper/people/:id/photo (crew today; 409 PENDING_WAGER, 404). Crew list photo_url points to these.

## Fleet §29
All: 403 MODULE_DISABLED / FEATURE_NOT_ENTITLED, 409 EMPLOYEE_INACTIVE. Features: home/checkout/checkin/trips → fleet.drivers; fuel → fleet.fuel; defects → fleet.maintenance. Shared body: clientRef (req), at (req after sign-out), lat, lng, offline. Photos first via POST /files: kind fleet_odometer, fleet_damage (JPEG ≤2 MB), fleet_fuel_receipt (JPEG/PNG/PDF ≤5 MB).
GET /fleet/home → {today, licence{number, expires_on, classes[], valid}|null, vehicle|null {id, vehicle_id, kind assigned|pool, started_at, code, plate, name, type_name, icon, fuel_type, tank_l, status, currentKm}, checkout|null, poolVehicles[], fuelCards[{id, code, provider, last4}], checklist{checkout[], checkin[]} items {id, label, label_ar, applies_to, required}, rules{photoRequired, poolCheckout}, features{fuel, defects}}.
POST /fleet/checkout {vehicleId, odometerKm, fuelPct?, photoFileId?, answers?[{itemId, ok, note?}], defects?, damageFileIds?[≤10], purpose?} → {id, code, duplicate, flags[offline, no_photo, failed_items, checks_missing, odometer_below]}. Errors 403 POOL_OFF; 404 Vehicle; 409 VEHICLE_NOT_AVAILABLE, NO_LICENCE, LICENCE_EXPIRED, VEHICLE_OUT, ALREADY_OUT, VEHICLE_ASSIGNED, DRIVER_BUSY; 400 at (>2 min future); online 400 photoFileId (photo required), 400 answers (required check missing).
POST /fleet/checkin {checkoutId?, odometerKm, fuelPct?, photoFileId?, answers?, defects?, damageFileIds?, reportDefect? (default true)} → {id, code, duplicate, flags[offline, no_photo_in, failed_items_in, odometer_below], workOrderId}. 409 NOT_OUT; 400 at.
POST /fleet/fuel {vehicleId?, litres ≤5000, amount, paidBy card|cash|account, fullTank (default true), odometerKm?, station?, fuelCardId? (req for card), receiptFileId?, note?} → {id, code, duplicate, flags[…], lPer100km}. Errors 400 vehicleId, 409 VEHICLE_DISPOSED, 409 CARD_NOT_ACTIVE, 400 filledAt, 400 amount.
GET /fleet/fuel?days=1..90 → {currency, rows[{id, code, vehicleCode, plate, filledAt, litres, amount, fullTank, odometerKm, station, paidBy, lPer100km, flags}]}.
POST /fleet/defects {vehicleId?, kind defect|breakdown, title 3..200, description?, odometerKm?, photoFileIds?[≤10]} → {id, code, duplicate}.
GET /fleet/trips?day → {day, timezone, trips[{id, vehicle_code, plate, started_at, ended_at, start_place, end_place, distance_m, moving_seconds, idle_seconds, max_speed_kmh, overspeed_count}], totals{trips, km, drivingMinutes}}.

## Visits
GET /visits?from&to (≤62 d) → items {id "<scheduleId>:<ruleDate>", scheduleCode, date, ruleDate, moved, status completed|not_done|rescheduled|started|missed|cancelled|planned, late, startedAt, completedAt, minutesInside, result|null, changedInPortal{kind moved|cancelled, newDate, reason}|null, updatedAt}.
