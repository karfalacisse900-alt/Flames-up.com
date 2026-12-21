export async function chatOperationID(sender: string, kind: string, target: string, key: string): Promise<string> {
  if (!/^[a-zA-Z0-9_.:-]{1,120}$/.test(key)) throw Error('CHAT_REQUEST_ID_INVALID');
  const bytes = new TextEncoder().encode(['captro-chat-v1',sender,kind,target,key.toLowerCase()].join('\0'));
  return [...new Uint8Array(await crypto.subtle.digest('SHA-256',bytes))].map(x=>x.toString(16).padStart(2,'0')).join('');
}
// Only the server creates this reference. Keep the authored message in the
// existing private body column, so older clients can also read the title/link.
export function interestAttachment(postID: string, title: string) {
  if (!/^[a-zA-Z0-9_-][a-zA-Z0-9_.:-]{0,119}$/.test(postID) || !title || /[\r\n]/.test(title)) {
    throw Error('INVALID_INTEREST_REFERENCE');
  }
  return { post_id: postID, title, url: 'https://captro.app/post/' + postID };
}

export function interestMessagePayload(row: any):
  (ReturnType<typeof interestAttachment> & {message:string; sample_id?:string}) | undefined {
  const reference = row?.media?.interest;
  if (!reference || row.group_id || typeof reference.post_id !== 'string' || typeof reference.title !== 'string'
      || typeof row.body !== 'string') return undefined;
  try {
    const expected = interestAttachment(reference.post_id, reference.title);
    const prefix = 'Re: ' + expected.title + '\n' + expected.url + '\n';
    if (reference.url !== expected.url || !row.body.startsWith(prefix) || row.body.length <= prefix.length) return undefined;
    const message = row.body.slice(prefix.length) as string;
    if (reference.call_id && typeof reference.sample_id === 'string') {
      const suffix = '\nWork sample: ' + interestAttachment(reference.sample_id,'Work sample').url;
      if (!message.endsWith(suffix)) return undefined;
      return { ...expected, message: message.slice(0,-suffix.length), sample_id: reference.sample_id };
    }
    return { ...expected, message };
  } catch {
    return undefined;
  }
}

export function sameChatOperation(existing: any, intended: any) {
  for (const key of ['sender_id','receiver_id','group_id','media_url','media_type']) {
    if ((existing[key]??null)!==(intended[key]??null)) throw Error('CHAT_REQUEST_ID_CONFLICT');
  }
  if (intended.media?.interest) {
    // The creator may have renamed their post since the first successful send.
    // Reconcile only the same listing and same authored note, never rewrite it.
    const saved = interestMessagePayload(existing);
    const request = interestMessagePayload(intended);
    if (!saved || !request || saved.post_id !== request.post_id || saved.message !== request.message || saved.sample_id !== request.sample_id) {
      throw Error('CHAT_REQUEST_ID_CONFLICT');
    }
  } else if ((existing.body ?? null) !== (intended.body ?? null)) throw Error('CHAT_REQUEST_ID_CONFLICT');
  return existing;
}
export async function persistChatOperation(row: any, read: () => Promise<any>, insert: () => Promise<void>) {
  const prior = await read();
  if (prior) return { row:sameChatOperation(prior,row), created:false };
  try { await insert(); return { row, created:true }; }
  catch(error) {
    // A dropped response or uniqueness race is reconciled, never overwritten.
    const committed = await read();
    if (committed) return { row:sameChatOperation(committed,row), created:false };
    throw error;
  }
}
