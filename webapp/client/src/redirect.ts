// MSAL redirect bridge: the redirect URI for silent token renewal in a hidden iframe.
import { broadcastResponseToMainFrame } from '@azure/msal-browser/redirect-bridge';

broadcastResponseToMainFrame().catch(() => window.location.replace('/'));
