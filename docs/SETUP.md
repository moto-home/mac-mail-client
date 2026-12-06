# Setup

## Requirements

- macOS 26 and Xcode 26
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

## Build and run

```sh
cp Config/Local.xcconfig.example Config/Local.xcconfig   # then fill in the client ids below
xcodegen generate
open MailClient.xcodeproj
```

Select the MailClient scheme and run. Without accounts, use **Debug › Load Sample Data** to try the interface.

Core tests run without Xcode's UI: `cd Packages/MailCore && swift test`.

## Google (Gmail)

1. Google Cloud Console: create a new project for this app.
2. APIs & Services › Library: enable **Gmail API** (later also Google Calendar API and People API).
3. Google Auth Platform › Audience: choose **Personal**. Only the Google account that created the project can sign in; no verification and no 7-day token expiry. This choice is permanent for the project.
4. Clients › Create client › type **iOS**, bundle id `io.github.moto-home.MailClient`.
5. Put the client id (`…apps.googleusercontent.com`) in `GOOGLE_CLIENT_ID`.

The redirect URI is the reversed client id (`com.googleusercontent.apps.…:/oauth2redirect`); the app builds it.

## Microsoft 365

1. Microsoft Entra admin center › App registrations › New registration.
2. Supported account types: any organizational directory and personal Microsoft accounts.
3. Authentication › Add a platform › **Mobile and desktop applications**, custom redirect URI:
   `msauth.io.github.moto-home.MailClient://auth`
4. API permissions › Microsoft Graph › Delegated: `openid`, `email`, `offline_access`, `User.Read`, `Mail.ReadWrite`, `Mail.Send`. Then **Grant admin consent**.
5. Put the Application (client) ID in `MICROSOFT_CLIENT_ID`.

## Where data lives

- Mail database: `~/Library/Containers/io.github.moto-home.MailClient/Data/Library/Application Support/…/mail.sqlite`
- OAuth tokens: your login keychain, service `io.github.moto-home.MailClient.oauth`
