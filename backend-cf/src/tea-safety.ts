export const teaReportTables: Record<string, string> = {
  tea_note: 'app_tea_conversations', tea_reply: 'app_tea_replies', club_message: 'app_group_messages',
};

// The database resolves ownership under the reporter's access rules. Never use
// client-supplied owner IDs or quote text as moderation evidence.
export async function resolveTeaReport(rpc: (name: string, body: any) => Promise<any>, actor: string, type: string, id: string) {
  if (!teaReportTables[type]) return null;
  const item = await rpc('captro_tea_report_target', {p_actor:actor,p_type:type,p_id:id});
  if (!item?.targetOwnerUserId || item.targetOwnerUserId === actor) throw Error('TEA_DISCUSSION_FORBIDDEN');
  return {ok:true, contentId:item.contentId, targetOwnerUserId:item.targetOwnerUserId};
}

export async function screenTeaWrite(c: any, text: string, surface: string,
  screen: (text: string, surface: string) => Promise<'allow'|'review'|'unavailable'>,
  fallback?: (text: string) => Promise<'allow'|'review'|'unavailable'>) {
  if (!text.trim()) return null;
  let decision = await screen(text, surface);
  if (decision === 'unavailable' && fallback) decision = await fallback(text);
  if (decision === 'allow') return null;
  return c.json({code:decision === 'review' ? 'CONTENT_NOT_ALLOWED' : 'MODERATION_UNAVAILABLE',
    detail:decision === 'review' ? 'This content cannot be posted. Please review Captro’s community guidelines.' : 'Content checks are temporarily unavailable. Your draft is safe; try again.'},
    decision === 'review' ? 422 : 503);
}
