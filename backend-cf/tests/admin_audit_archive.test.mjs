import assert from 'node:assert/strict';
import test from 'node:test';
import { projectAdminAuditEvent } from '../scripts/project-admin-audit-event.mjs';

const row = {
  id: 'f069ef31-a5da-44e7-917b-25fb4b74b2d7', actor_admin_user_id: 'legacy-staff-id',
  actor_role: 'moderator', action_type: 'reported_message_viewed', target_type: 'club_message',
  target_id: 'f509138a-ea5a-49e3-bc18-53bcd1847751', created_at: '2026-10-10T01:02:03+00:00',
};
const enabled = { enabled: true };

test('archive projection is disabled by default and ordinary user activity is excluded', () => {
  assert.equal(projectAdminAuditEvent(row), null);
  assert.equal(projectAdminAuditEvent(row, { enabled: 'true' }), null);
  for (const actor_role of ['user', 'system']) {
    assert.equal(projectAdminAuditEvent({ ...row, actor_role }, enabled), null);
  }
});

test('only approved fields leave the row and legacy identity stays stable across retries', () => {
  const sensitive = 'synthetic private evidence, message excerpt, credential';
  const input = { ...row, reason: sensitive, internal_note: sensitive, request_id: sensitive,
    before_state: { dm: sensitive }, after_state: { secret: sensitive }, target_user_id: sensitive,
    unrecognized_field: sensitive, metadata: { result: { ok: false, error: sensitive }, credential: sensitive } };
  const event = projectAdminAuditEvent(input, enabled);
  assert.deepEqual(Object.keys(event).sort(), ['schema_version', 'event_id', 'occurred_at', 'actor_id',
    'actor_role', 'action', 'target_type', 'target_id', 'succeeded'].sort());
  assert.equal(event.succeeded, false);
  assert.equal(event.event_id, row.id);
  assert.equal(event.target_id, row.target_id);
  assert.equal(event.occurred_at, '2026-10-10T01:02:03.000Z');
  assert.match(event.actor_id, /^sha256:[0-9a-f]{64}$/);
  assert.deepEqual(projectAdminAuditEvent(input, enabled), event);
  assert.ok(!JSON.stringify(event).includes(sensitive));
  const untrusted = projectAdminAuditEvent({ ...row, target_id: sensitive, metadata: { result: { ok: sensitive } } }, enabled);
  assert.ok(!JSON.stringify(untrusted).includes(sensitive));
  assert.ok(!Object.hasOwn(untrusted, 'succeeded'));
});

test('new classifications and malformed rows fail without echoing input', () => {
  for (const field of ['actor_role', 'action_type', 'target_type', 'created_at']) {
    assert.throws(() => projectAdminAuditEvent({ ...row, [field]: 'private-value' }, enabled),
      error => !error.message.includes('private-value'));
  }
  assert.throws(() => projectAdminAuditEvent({ ...row, id: '' }, enabled), /identifier missing/);
});
