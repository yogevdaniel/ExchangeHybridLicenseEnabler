import { createRemoteJWKSet, jwtVerify, type JWTVerifyGetKey } from 'jose';
import { ROLES, type Role } from '../../shared/types.ts';

export interface Principal {
  oid: string;
  upn: string;
  name: string;
  roles: string[];
}

export type VerifyToken = (token: string) => Promise<Principal>;

export const SCOPE_NAME = 'access_as_user';

export function createEntraVerifier(tenantId: string, clientId: string, getKey?: JWTVerifyGetKey): VerifyToken {
  const keys = getKey ?? createRemoteJWKSet(new URL(`https://login.microsoftonline.com/${tenantId}/discovery/v2.0/keys`));
  return async (token) => {
    const { payload } = await jwtVerify(token, keys, {
      issuer: `https://login.microsoftonline.com/${tenantId}/v2.0`,
      audience: [clientId, `api://${clientId}`],
      algorithms: ['RS256'],
      requiredClaims: ['exp', 'oid'],
    });
    // Delegated access tokens only; this also rejects ID tokens, which share the audience.
    if (!String(payload.scp ?? '').split(' ').includes(SCOPE_NAME)) throw new Error('Missing scope');
    const upn = String(payload.preferred_username ?? payload.upn ?? payload.oid);
    return {
      oid: String(payload.oid),
      upn,
      name: String(payload.name ?? upn),
      roles: Array.isArray(payload.roles) ? payload.roles.map(String) : [],
    };
  };
}

/** Highest app role; Admin includes Operator, which includes Reader. */
export function highestRole(roles: string[]): Role | null {
  return [...ROLES].reverse().find((r) => roles.includes(r)) ?? null;
}

export function atLeast(role: Role, required: Role): boolean {
  return ROLES.indexOf(role) >= ROLES.indexOf(required);
}
