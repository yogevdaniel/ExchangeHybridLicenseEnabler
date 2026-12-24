import { createLocalJWKSet, exportJWK, generateKeyPair, SignJWT } from 'jose';
import { beforeAll, describe, expect, it } from 'vitest';
import { createEntraVerifier, type VerifyToken } from '../server/src/auth.ts';

const TENANT = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const CLIENT = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
let sign: (claims: Record<string, unknown>, issuer?: string, audience?: string) => Promise<string>;
let verify: VerifyToken;

beforeAll(async () => {
  const { publicKey, privateKey } = await generateKeyPair('RS256');
  verify = createEntraVerifier(TENANT, CLIENT, createLocalJWKSet({ keys: [{ ...(await exportJWK(publicKey)), alg: 'RS256' }] }));
  sign = (claims, issuer = `https://login.microsoftonline.com/${TENANT}/v2.0`, audience = CLIENT) =>
    new SignJWT(claims).setProtectedHeader({ alg: 'RS256' }).setIssuer(issuer).setAudience(audience).setExpirationTime('5m').sign(privateKey);
});

const claims = { oid: 'o1', preferred_username: 'user1@contoso.com', scp: 'access_as_user', roles: ['Operator'] };

describe('Entra token verification', () => {
  it('accepts a delegated v2 access token for either audience form', async () => {
    expect(await verify(await sign(claims))).toMatchObject({ upn: 'user1@contoso.com', roles: ['Operator'] });
    await expect(verify(await sign(claims, undefined, `api://${CLIENT}`))).resolves.toBeTruthy();
  });

  it('rejects ID tokens, other tenants and other audiences', async () => {
    const { scp: _, ...idTokenClaims } = claims;
    await expect(verify(await sign(idTokenClaims))).rejects.toThrow();
    await expect(verify(await sign(claims, 'https://login.microsoftonline.com/other/v2.0'))).rejects.toThrow();
    await expect(verify(await sign(claims, undefined, 'api://someone-else'))).rejects.toThrow();
  });
});
