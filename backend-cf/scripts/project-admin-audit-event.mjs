import { createHash } from 'node:crypto';

// Offline projection for public.app_audit_logs. No reader, destination or scheduler is configured.
const staffRoles = new Set(['owner', 'admin', 'moderator', 'support', 'viewer']);
const actions = new Set([
  'assign_admin_role', 'category_changed', 'comment_removed', 'comment_restored', 'commerce_purchase_refunded',
  'content_removed_from_report', 'creator_support_enrollment_failed', 'earning_release_reviewed', 'internal_note_added',
  'media_approved', 'media_rejected', 'message_removed_from_report', 'post_location_cleared', 'post_marked_safe',
  'post_removed', 'post_removed_from_discover', 'post_restored', 'remove_post', 'reported_message_removed',
  'reported_message_viewed', 'user_banned', 'user_restricted', 'user_suspended', 'user_unbanned', 'user_warned',
  'username_force_changed',
  ...['assign', 'dismiss', 'duplicate', 'escalate', 'note', 'remove_reported_content', 'resolve', 'review',
    'warn', 'restrict', 'suspend', 'ban', 'reinstate', 'role', 'appeal_review', 'appeal_uphold'].map(x => 'console_' + x),
  ...['pending', 'open', 'under_review', 'in_review', 'dismissed', 'action_taken', 'escalated', 'duplicate',
    'closed'].map(x => 'report_' + x),
]);
const targets = new Set(['admin_access', 'appeal', 'club_message', 'comment', 'creator_support_enrollment',
  'media_asset', 'message', 'post', 'purchase', 'reply', 'report', 'tea_note', 'tea_reply', 'user', 'unknown']);
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function reference(value, kind) {
  if (typeof value !== 'string' || !value.trim()) throw new Error('Audit identifier missing');
  if (uuid.test(value)) return value.toLowerCase();
  // Historical IDs have no fixed format. Keep a reproducible reference without exporting free text.
  return 'sha256:' + createHash('sha256').update(kind + '\0' + value).digest('hex');
}

export function projectAdminAuditEvent(row, { enabled = false } = {}) {
  if (enabled !== true) return null;
  if (row?.actor_role === 'system' || row?.actor_role === 'user') return null;
  if (!staffRoles.has(row?.actor_role) || !actions.has(row?.action_type) || !targets.has(row?.target_type)) {
    throw new Error('Unrecognized staff audit classification');
  }
  if (typeof row.created_at !== 'string' || !/^\d{4}-\d{2}-\d{2}T/.test(row.created_at) ||
      !Number.isFinite(Date.parse(row.created_at))) throw new Error('Invalid audit timestamp');

  const event = {
    schema_version: 1,
    event_id: reference(row.id, 'event'),
    occurred_at: new Date(row.created_at).toISOString(),
    actor_id: reference(row.actor_admin_user_id, 'account'),
    actor_role: row.actor_role,
    action: row.action_type,
    target_type: row.target_type,
    target_id: reference(row.target_id, row.target_type === 'user' ? 'account' : row.target_type),
  };
  // Console records include denied attempts. Copy only the typed outcome.
  const ok = row.metadata?.result?.ok;
  if (typeof ok === 'boolean') event.succeeded = ok;
  return event;
}
