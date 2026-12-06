import Foundation
import Testing
@testable import MailCore

@Suite struct OAuthTests {
    @Test func pkceMatchesRFC7636Example() {
        // RFC 7636, Appendix B.
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(pkce.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func randomVerifierHasValidLength() {
        let verifier = PKCE().verifier
        #expect((43...128).contains(verifier.count))
        #expect(PKCE().verifier != verifier)
    }

    @Test func googleRedirectUsesReversedClientId() {
        let google = OAuthProvider.google(clientId: "123-abc.apps.googleusercontent.com")
        #expect(google.redirectURI == "com.googleusercontent.apps.123-abc:/oauth2redirect")
        #expect(google.callbackScheme == "com.googleusercontent.apps.123-abc")
    }

    @Test func microsoftRedirectUsesBundleId() {
        let ms = OAuthProvider.microsoft(clientId: "id", bundleId: "com.example.Mail")
        #expect(ms.redirectURI == "msauth.com.example.Mail://auth")
        #expect(ms.scopes.contains("offline_access"))
        #expect(ms.authorizeURL.absoluteString.contains("/common/"))
        let single = OAuthProvider.microsoft(clientId: "id", bundleId: "b", tenant: "contoso.com")
        #expect(single.authorizeURL.absoluteString == "https://login.microsoftonline.com/contoso.com/oauth2/v2.0/authorize")
        #expect(single.tokenURL.absoluteString == "https://login.microsoftonline.com/contoso.com/oauth2/v2.0/token")
    }

    @Test func errorDescriptionDecodesPlusAsSpace() {
        let p = OAuthProvider.microsoft(clientId: "id", bundleId: "b")
        #expect(throws: OAuthError.authorizationDenied("invalid_request: AADSTS50194: Use a tenant")) {
            try p.authorizationCode(from: URL(string: "msauth.b://auth?error=invalid_request&error_description=AADSTS50194:+Use+a+tenant&state=s")!,
                                    expectedState: "s")
        }
    }

    @Test func authorizationURLCarriesPKCEAndState() throws {
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        let url = OAuthProvider.google(clientId: "123-abc.apps.googleusercontent.com").authorizationURL(state: "s1", pkce: pkce)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(query["state"] == "s1")
        #expect(query["code_challenge"] == pkce.challenge)
        #expect(query["code_challenge_method"] == "S256")
        #expect(query["access_type"] == "offline")
        #expect(query["scope"]?.contains("gmail.modify") == true)
    }

    @Test func callbackParsing() throws {
        let p = OAuthProvider.microsoft(clientId: "id", bundleId: "b")
        #expect(try p.authorizationCode(from: URL(string: "msauth.b://auth?code=abc&state=s")!, expectedState: "s") == "abc")
        #expect(throws: OAuthError.stateMismatch) {
            try p.authorizationCode(from: URL(string: "msauth.b://auth?code=abc&state=x")!, expectedState: "s")
        }
        #expect(throws: OAuthError.authorizationDenied("access_denied: User cancelled")) {
            try p.authorizationCode(from: URL(string: "msauth.b://auth?error=access_denied&error_description=User%20cancelled")!,
                                    expectedState: "s")
        }
    }

    @Test func tokenRequestIsFormEncodedWithVerifier() throws {
        let pkce = PKCE(verifier: "v+1")
        let request = OAuthProvider.microsoft(clientId: "id", bundleId: "b").tokenRequest(code: "c", pkce: pkce)
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(request.httpMethod == "POST")
        #expect(body.contains("grant_type=authorization_code"))
        #expect(body.contains("code_verifier=v%2B1"))
        #expect(!body.contains("client_secret"))
    }

    @Test func refreshResponseWithoutRefreshTokenKeepsPrevious() throws {
        let now = Date(timeIntervalSince1970: 0)
        let data = Data(#"{"access_token":"new","expires_in":3600,"token_type":"Bearer"}"#.utf8)
        let tokens = try OAuthTokens.decode(data, previousRefreshToken: "old-refresh", now: now)
        #expect(tokens == OAuthTokens(accessToken: "new", refreshToken: "old-refresh", expiresAt: Date(timeIntervalSince1970: 3600)))
        #expect(!tokens.needsRefresh(now: now))
        #expect(tokens.needsRefresh(now: Date(timeIntervalSince1970: 3550)))
    }

    @Test func profileDecoding() throws {
        #expect(try ProfileFetcher.decodeGmail(Data(#"{"emailAddress":"me@gmail.com","messagesTotal":1}"#.utf8)).email == "me@gmail.com")
        let graph = try ProfileFetcher.decodeGraph(Data(#"{"displayName":"Ana","mail":null,"userPrincipalName":"ana@contoso.com"}"#.utf8))
        #expect(graph == AccountProfile(email: "ana@contoso.com", displayName: "Ana"))
    }
}
