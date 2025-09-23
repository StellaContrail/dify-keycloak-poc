# 設計書

## 1. 概要

本設計では、`https://app.example.com` をエントリポイントとする Web アプリケーション環境に対し、**OIDC (OpenID Connect)** によるユーザ認証を導入する。

認証ゲートウェイには **nginx + oauth2-proxy** を使用し、IdP には **Keycloak** を利用する。
アプリケーション基盤は **Dify** を利用し、認証後のリクエストは Dify Upstream にプロキシされる。

## 2. ドメイン構成

* **アプリケーション**

  * `https://app.example.com` = `$APP_WEB_URL`
  * nginx + oauth2-proxy により OIDC 認証必須
  * 認証後のリクエストは Dify Upstream に転送される

* **認証基盤 (IdP)**

  * `https://auth.example.com` = `$AUTH_WEB_URL`
  * nginx が vhost として受け、内部の Keycloak にプロキシ

## 3. 認証フロー概要

1. ユーザーが `app.example.com` にアクセスすると、nginx が `auth_request` により oauth2-proxy に認証可否を問い合わせる。
2. 認証済みであればそのまま Dify Upstream にリクエストを転送する。
3. 未認証であれば、nginx が `/oauth2/sign_in?rd=<元URL>` にリダイレクトする。
4. oauth2-proxy が Keycloak との **OIDC Authorization Code Flow** を実行する。
5. 認証成功後、Cookie セッションを発行し、rd（元URL）へリダイレクトする。

## 4. シーケンス図

### Keycloak を認証基盤にする場合
```mermaid
sequenceDiagram
    autonumber
    participant B as Browser / API Client
    participant N as NGINX (EXPOSE 443/TCP)<br/>app.example.com / auth.example.com
    participant O as oauth2-proxy (内部コンテナ)
    participant K as Keycloak (IdP, 内部コンテナ)
    participant D as Dify Upstream (内部コンテナ)

    B->>N: GET https://app.example.com/
    N->>O: internal /oauth2/auth

    alt 認証済み
        O-->>N: 200 OK (X-Auth-Request-* ヘッダ)
        N->>D: Proxy to Dify Upstream
        D-->>N: 200 OK
        N-->>B: 200 OK (コンテンツ)
    else 未認証
        O-->>N: 401 Unauthorized
        N-->>B: 302 Location: /oauth2/sign_in?rd=https://app.example.com/

        %% サインイン開始
        B->>N: GET /oauth2/sign_in?rd=https://app.example.com/
        N->>O: /oauth2/sign_in?rd=https://app.example.com/

        %% ▼ OIDC 標準フロー
        alt OIDC Authorization Code Flow
            O-->>B: 302 → https://auth.example.com/realms/{realm}/protocol/openid-connect/auth?client_id=...&redirect_uri=https://app.example.com/oauth2/callback&scope=openid&response_type=code&state=...&nonce=...
            B->>N: (nginx が受け, 内部で Keycloak にプロキシ)
            N->>K: /auth リクエスト
            K-->>B: Login page
            B->>K: POST credentials
            K-->>B: 302 Location: https://app.example.com/oauth2/callback?code=...
            B->>N: /oauth2/callback?code=...
            N->>O: /oauth2/callback
            O->>K: /token
            K-->>O: id_token, access_token
        end
        %% ▲ OIDC 標準フロー

        %% セッション確立
        O-->>B: Set-Cookie oauth2_proxy=...
        O-->>B: 302 Location: https://app.example.com/   (rd に基づく)

        %% 再アクセス
        B->>N: GET https://app.example.com/ (Cookie付き)
        N->>O: /oauth2/auth (Cookie付き)
        O-->>N: 200 OK
        N->>D: Proxy to Dify Upstream
        D-->>N: 200 OK
        N-->>B: 200 OK
    end
```

### Entra ID を認証基盤にする場合
```mermaid
sequenceDiagram
    autonumber
    participant B as Browser / API Client
    participant N as NGINX (EXPOSE 443/TCP)<br/>app.example.com / auth.example.com
    participant O as oauth2-proxy (内部コンテナ)
    participant K as Keycloak (IdPブローカー, 内部コンテナ)
    participant E as Entra ID (外部 IdP)
    participant D as Dify Upstream (内部コンテナ)

    %% 1) 初回アクセス
    B->>N: GET https://app.example.com/
    N->>O: internal /oauth2/auth

    alt 認証済み
        O-->>N: 200 OK (X-Auth-Request-* ヘッダ)
        N->>D: Proxy to Dify Upstream
        D-->>N: 200 OK
        N-->>B: 200 OK
    else 未認証
        O-->>N: 401 Unauthorized
        N-->>B: 302 Location: /oauth2/sign_in?rd=https://app.example.com/

        %% 2) サインイン開始（oauth2-proxy）
        B->>N: GET /oauth2/sign_in?rd=https://app.example.com/
        N->>O: /oauth2/sign_in?rd=https://app.example.com/

        %% 3) oauth2-proxy -> Keycloak (標準OIDC認可コード)
        O-->>B: 302 → https://auth.example.com/realms/{realm}/protocol/openid-connect/auth?client_id=...&redirect_uri=https://app.example.com/oauth2/callback&scope=openid&response_type=code&state=...&nonce=...
        B->>N: (nginx が受け, 内部で Keycloak にプロキシ)
        N->>K: /protocol/openid-connect/auth ...

        %% 4) Keycloak が Entra ID へ委譲（ブローカー）
        K-->>B: 302 → https://login.microsoftonline.com/{tenant}/oauth2/v2.0/authorize?client_id=...&redirect_uri=https://auth.example.com/realms/{realm}/broker/entra/endpoint&scope=openid%20profile&response_type=code&state=...&nonce=...
        B->>E: GET /oauth2/v2.0/authorize?...

        %% 5) Entra ID ログイン
        E-->>B: Login page (Entra ID)
        B->>E: Submit credentials
        E-->>B: 302 Location: https://auth.example.com/realms/{realm}/broker/entra/endpoint?code=...

        %% 6) Keycloak が Entra のコードを交換
        B->>N: (nginx 経由で Keycloak にアクセス)
        N->>K: /realms/{realm}/broker/entra/endpoint?code=...
        K->>E: POST /oauth2/v2.0/token (authorization_code → tokens)
        E-->>K: 200 { id_token, access_token }

        %% 7) Keycloak -> oauth2-proxy 正規フロー継続
        K-->>B: 302 Location: https://app.example.com/oauth2/callback?code=...
        B->>N: GET /oauth2/callback?code=...
        N->>O: /oauth2/callback?code=...
        O->>K: POST /realms/{realm}/protocol/openid-connect/token (code 交換)
        K-->>O: 200 { id_token, access_token }

        %% 8) セッション確立と復帰
        O-->>B: Set-Cookie oauth2_proxy=... (HttpOnly, Secure, SameSite)
        O-->>B: 302 Location: https://app.example.com/ (rd に基づく)

        %% 9) 再アクセス
        B->>N: GET https://app.example.com/ (Cookie付き)
        N->>O: /oauth2/auth (Cookie付き)
        O-->>N: 200 OK
        N->>D: Proxy to Dify Upstream
        D-->>N: 200 OK
        N-->>B: 200 OK
    end
```

## 5. nginx.conf ポイント

* `auth_request /oauth2/auth;` を利用して認証可否を判定する。
* `/oauth2/auth` は `internal;` 指定し、外部アクセス不可とする。
* `error_page 401 = @oauth2_signin;` を設定し、未認証時はサインインに誘導する。
* `@oauth2_signin` ハンドラで `/oauth2/sign_in?rd=$scheme://$host$request_uri` にリダイレクトし、ログイン完了後に元の URL へ戻る。

## 6. セキュリティ考慮事項

1. **EXPOSE されるのは nginx のみ**

   * oauth2-proxy, Keycloak, Dify Upstream は外部非公開とする。

2. **オリジン/ドメイン分離（`app` と `auth`）**

   * アプリ：`https://app.example.com`、認証基盤：`https://auth.example.com` を**別オリジン**で運用する。
   * 目的：XSS などアプリ側インシデント時に **IdP セッション Cookie の横展開を防ぐ**、責務分離、将来の **SSO（複数アプリ）** への拡張容易化。
   * 運用要点：

     * Cookie は\*\*ホスト限定（host-only）\*\*で発行し、`Domain=.example.com` のようなワイルドカードは使用しない。
     * Keycloak クライアントはアプリごとに分離し、`redirect_uri` は **完全一致**で厳格に許可（ワイルドカード禁止）。
     * `SameSite` は少なくとも `Lax`（可能なら `Strict`）、`Secure`/`HttpOnly` を付与。

3. **オープンリダイレクト対策**

   * oauth2-proxy の `--allowed-redirect-domains=app.example.com` を設定し、`rd` パラメータ経由の外部ドメインへの誘導を禁止。

4. **Cookie セキュリティ**

   * セッション Cookie に `Secure; HttpOnly; SameSite=Lax` を必須化。
   * 有効期間・更新：`--cookie-expire` と `--cookie-refresh` を適切に設定（長期固定セッションを避ける）。

5. **OIDC フローの安全性**

   * **Authorization Code + PKCE** を使用（Implicit/Hybrid は不使用）。
   * `state` / `nonce` を検証し CSRF・リプレイを防止。
   * Keycloak クライアントのスコープ/クレームは**最小権限**（PII の不要送出禁止）。

6. **TLS 強制**

   * 外部通信は TLS1.2+ を必須化し、弱い暗号スイートを無効化。
   * 証明書は自動更新（例：ACME）を導入し期限切れを防ぐ。
   * 必要に応じて内部通信（nginx ↔ oauth2-proxy ↔ Keycloak ↔ Dify Upstream）も暗号化を検討。

7. **セキュリティヘッダの適用（nginx）**

   * `Strict-Transport-Security`（HSTS）
   * `X-Frame-Options` または `frame-ancestors`（Clickjacking 対策）
   * `X-Content-Type-Options: nosniff`
   * `Content-Security-Policy`（可能な限り厳格に／インラインは nonce 方式）

## 7. 想定する利用者別の動作

* **ヒューマンユーザ**

  * ブラウザで `app.example.com` にアクセス
  * Keycloak ログイン
  * 認証成功後に Dify UI を利用可能

* **API クライアント**

  * `app.example.com/v1/` など Dify API エンドポイントにアクセス
  * API Key による認証を実施
