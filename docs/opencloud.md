# OpenCloud einrichten

## 1. Anmelde-Client

**Standard: nichts zu tun.** Die App nutzt den eingebauten iOS-Client von OpenCloud
(`OpenCloudIOS`, Rückleitung `oc://ios.opencloud.eu`), den jede OpenCloud-Installation
schon kennt. Beim Login zeigt OpenCloud deshalb den Namen der OpenCloud-iOS-App an.

**Optional: eigener Client „JokeschApp“.** Wer im Login den Namen „Jokesch App“ sehen will,
trägt den folgenden Client ein und stellt in `ios/Config.xcconfig` `OIDC_CLIENT_ID = JokeschApp`
und `OIDC_REDIRECT_URI = de.jokesch.app:/$()/oauth/callback` ein.

Die App meldet sich über den eingebauten Login von OpenCloud an (OpenID Connect).
Dafür braucht OpenCloud einen eigenen Client-Eintrag. Er steht im Abschnitt
`idp.clients` der `opencloud.yaml` ([Doku](https://docs.opencloud.eu/docs/dev/server/services/idp/information)).

Wichtig: Sobald dieser Abschnitt existiert, muss er **alle** Clients enthalten,
auch die Standard-Clients von OpenCloud. Sonst funktionieren Web, Desktop- und
Handy-Apps von OpenCloud nicht mehr. Vorher die aktuelle Konfiguration sichern.

```yaml
idp:
  clients:
    # --- Standard-Clients von OpenCloud (Adresse anpassen) ---
    - id: web
      name: OpenCloud Web App
      trusted: true
      redirect_uris:
        - https://cloud.damjay.net/
        - https://cloud.damjay.net/oidc-callback.html
        - https://cloud.damjay.net/oidc-silent-redirect.html
      origins:
        - https://cloud.damjay.net
      application_type: web
    - id: OpenCloudDesktop
      name: OpenCloud Desktop Client
      redirect_uris: [http://127.0.0.1, http://localhost]
      application_type: native
    - id: OpenCloudAndroid
      name: OpenCloud Android App
      redirect_uris: [oc://android.opencloud.eu]
      application_type: native
    - id: OpenCloudIOS
      name: OpenCloud iOS App
      redirect_uris: [oc://ios.opencloud.eu]
      application_type: native
    # --- Jokesch-App ---
    - id: JokeschApp
      name: Jokesch App
      trusted: false
      secret: ""
      redirect_uris:
        - de.jokesch.app://oauth/callback
      application_type: native
```

Die Standard-Einträge oben stammen aus der Doku. Vergleiche sie vor dem Einspielen
mit dem, was eure Installation heute nutzt.

## 2. Wer darf Projekt-Spaces anlegen?

Der App-Server legt Spaces mit dem Konto der Person an, die das Projekt erstellt.
Admins und Projektleiter der App brauchen deshalb in OpenCloud die Rolle
**Space Admin** (oder Admin). Mitarbeiter brauchen keine besondere Rolle.

## 3. Prüfen

- `https://cloud.damjay.net/.well-known/openid-configuration` liefert JSON.
- Nach dem ersten Login in der App erscheint der Mitarbeiter unter *Mehr → Mitarbeiter und Rollen*.
