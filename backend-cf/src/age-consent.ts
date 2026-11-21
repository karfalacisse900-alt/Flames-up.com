// Captro's existing combined checkbox is a 16+ self-attestation, not verified ID.
export const captroTermsVersion = '2026-07-03';
export function validAgeConsent(version: unknown, acceptedAt: unknown, now=Date.now()) {
  return version === captroTermsVersion && typeof acceptedAt === 'string' &&
    Number.isFinite(Date.parse(acceptedAt)) && Date.parse(acceptedAt) <= now + 300_000 &&
    Date.parse(acceptedAt) >= Date.parse(captroTermsVersion);
}
