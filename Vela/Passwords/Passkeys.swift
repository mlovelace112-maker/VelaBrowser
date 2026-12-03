import AppKit
import Security
import WebKit

/// Passkeys, and why Vela politely says "not here" to them.
///
/// **The limit (checked December 2026, macOS 27):** a website asks for a
/// passkey through WebAuthn (`navigator.credentials`). In an app built on
/// WebKit like Vela, macOS only answers that for browsers Apple has given a
/// special permission ("Web Browser Public Key Credential"). Apple grants it
/// only to apps in its paid developer program, signed with that account.
/// Vela is signed with a free Apple Development certificate, so the Mac
/// refuses every passkey request from Vela: passkeys saved in Passwords,
/// "use your iPhone" QR codes and USB security keys alike.
///
/// **What used to happen:** WebKit still told sites "yes, this browser has
/// passkeys", so sites like Google, Microsoft, GitHub and Amazon jumped
/// straight to "Use your passkey", which then failed or hung, and you were
/// stuck on the sign-in page.
///
/// **What Vela does now:** this small script tells sites the truth, "no
/// passkeys here", so they show the password (and 2FA code) sign-in that
/// Vela can fill for you. If a site asks for a passkey anyway, it gets a
/// quick "cancelled" answer (sites then offer "Try another way") and Vela
/// shows a note with an "Open in Safari" button for sites that only allow
/// passkeys.
///
/// Once Apple grants Vela the permission and a release is signed with it,
/// `isAllowedByApple` turns true, this script switches itself off, and
/// passkeys go through macOS like they do in Safari. No code change needed.
enum Passkeys {
    /// True when this copy of Vela was signed with Apple's passkey permission.
    static let isAllowedByApple: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(
            task, "com.apple.developer.web-browser.public-key-credential" as CFString, nil)
        return (value as? Bool) == true
    }()

    static func script() -> WKUserScript {
        let source = """
        (() => {
          if (!window.PublicKeyCredential || !navigator.credentials) return;
          const post = (kind) => {
            try { window.webkit.messageHandlers.\(ContentBlocker.messageName).postMessage({ type: 'passkey', kind }); } catch (e) {}
          };
          const no = () => Promise.resolve(false);
          try { PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable = no; } catch (e) {}
          try { PublicKeyCredential.isConditionalMediationAvailable = no; } catch (e) {}
          try {
            if (PublicKeyCredential.getClientCapabilities) {
              PublicKeyCredential.getClientCapabilities = () => Promise.resolve({
                conditionalGet: false, conditionalCreate: false, hybridTransport: false,
                passkeyPlatformAuthenticator: false, userVerifyingPlatformAuthenticator: false,
              });
            }
          } catch (e) {}
          for (const name of ['get', 'create']) {
            const original = navigator.credentials[name];
            if (typeof original !== 'function') continue;
            const replacement = function (options) {
              if (options && options.publicKey) {
                // "Passkey autofill" runs quietly on every login page: no note for that.
                if (options.mediation !== 'conditional') post(name);
                return Promise.reject(new DOMException('Passkeys are not available in this browser.', 'NotAllowedError'));
              }
              return original.apply(navigator.credentials, arguments);
            };
            try { navigator.credentials[name] = replacement; } catch (e) {}
          }
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    /// Opens the page in Safari, which can use your passkeys.
    static func openInSafari(_ url: URL) {
        guard let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") else {
            NSWorkspace.shared.open(url)
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: safari, configuration: NSWorkspace.OpenConfiguration())
    }
}
