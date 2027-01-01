# Upload to TestFlight from GitHub

The `TestFlight` workflow builds the iOS app on a GitHub Mac, signs it with Apple's cloud-managed distribution certificate and uploads it. It runs only when someone starts it from **Actions > TestFlight > Run workflow** on `main`. Nothing goes to App Store review.

## Repository secrets

Add these once in **Settings > Secrets and variables > Actions**:

| Secret | Where it comes from |
| --- | --- |
| `APPLE_TEAM_ID` | Apple Developer account, Membership details |
| `ASC_KEY_ID` | App Store Connect, Users and Access > Integrations. The key needs the Admin role, because only Admin keys can use the cloud-managed certificate |
| `ASC_ISSUER_ID` | Same page, above the list of keys |
| `ASC_KEY_P8` | The full text of the `.p8` file. It can be downloaded only once |
| `IOS_SUPABASE_URL`, `IOS_SUPABASE_ANON_KEY` | Supabase project PassGen-Mobile. Use the publishable key, because Supabase retires the older anon keys in early 2027. Never use a secret key here |
| `IOS_REVENUECAT_API_KEY` | RevenueCat, the public Apple key that starts with `appl_` |
| `IOS_GOOGLE_IOS_CLIENT_ID`, `IOS_GOOGLE_SERVER_CLIENT_ID` | Google Cloud project PassGen, Credentials: the iOS client, and the web client named PassGen Mobile that Supabase accepts |

## Version numbers

Raise `MARKETING_VERSION` after a version is approved. The build number rises by itself when it is already used.
