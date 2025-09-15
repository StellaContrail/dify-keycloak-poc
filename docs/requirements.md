# 要件文書

## 概要

本システムは、Web UI（Dify UI / Parsing Tool UI）と API 群（Dify API / Parsing Tool API）を統合的に管理する認証・認可基盤を提供する。
ブラウザ利用者は Cookie ベースのシングルサインオン、クライアント/サービスはトークンベースの認証を利用し、Dify API は独自の API Key 認証で動作する。
Nginx、oauth2-proxy、Keycloak、Apache APISIX を組み合わせて、セキュリティ・可観測性・スケーラビリティを確保する。

## アーキテクチャ

### AsIs
![](./before.drawio.png)

### ToBe
![](./after.drawio.png)

## 要件

### 要件 1

**ユーザーストーリー:** 開発者として、UI アプリケーションを統一的に SSO で保護したいので、ユーザ管理の一元化を実現できる

#### 受入基準

1. WHEN ユーザーが UI へアクセスする THEN Nginx は oauth2-proxy 経由で Keycloak にリダイレクトする SHALL
2. WHEN Keycloak で認証が成功する THEN oauth2-proxy はセッション Cookie を発行する SHALL
3. WHEN Cookie が有効な場合 THEN Nginx は Dify UI / Parsing Tool UI へリクエストを転送する SHALL

### 要件 2

**ユーザーストーリー:** API クライアントとして、JWT トークンで認証したいので、Keycloak 発行のトークンを使って Parsing Tool API を利用できる

#### 受入基準

1. WHEN クライアントが `Authorization: Bearer <JWT>` を送信する THEN APISIX は Keycloak の公開鍵で署名検証する SHALL
2. WHEN JWT が有効かつ必要なスコープ/ロールを持つ THEN APISIX は Parsing Tool API にリクエストを転送する SHALL
3. WHEN JWT が期限切れまたは不正な場合 THEN APISIX は `401 Unauthorized` を返す SHALL


### 要件 3

**ユーザーストーリー:** Dify 利用者として、既存の API Key で認証したいので、APISIX 経由でも Dify ネイティブ認証を利用できる

#### 受入基準

1. WHEN クライアントが Dify API Key を送信する THEN APISIX はヘッダをサニタイズし、そのまま Dify API に転送する SHALL
2. WHEN 不正なヘッダ（JWT 等）が含まれる THEN APISIX はそれを削除して転送する SHALL
3. WHEN API Key が不正または欠落している THEN Dify API は `401 Unauthorized` を返す SHALL


### 要件 4

**ユーザーストーリー:** 運用者として、不正利用を防止したいので、API ごとにレート制限を適用できる

#### 受入基準

1. WHEN クライアントが 60 秒間に 120 リクエストを超える場合 THEN APISIX は `429 Too Many Requests` を返す SHALL
2. WHEN レート制限が発動する THEN APISIX は `Retry-After` ヘッダを返す SHALL
3. WHEN 正常なリクエストであれば THEN レート制限は発動しない SHALL


### 要件 5

**ユーザーストーリー:** 開発者として、観測性を高めたいので、全リクエストを追跡可能にしたい

#### 受入基準

1. WHEN リクエストが UI または API に到達する THEN ゲートウェイは `X-Request-ID` を発行または引き継ぐ SHALL
2. WHEN ログが出力される THEN すべてのログには `request_id`, `client_ip`, `latency_ms`, `route_name` が含まれる SHALL
3. WHEN JWT または API Key が存在する THEN そのハッシュ値をログに記録する SHALL


### 要件 6

**ユーザーストーリー:** ユーザーとして、ログアウト操作をしたいので、セッションと Keycloak のセッションが両方終了する

#### 受入基準

1. WHEN ユーザーがログアウト操作を実行する THEN oauth2-proxy はセッション Cookie を削除する SHALL
2. WHEN oauth2-proxy がログアウトを処理する THEN Keycloak のエンドセッションエンドポイントを呼び出す SHALL
3. WHEN 両方のセッションが終了する THEN 再アクセス時に再認証を要求する SHALL


### 要件 7

**ユーザーストーリー:** システム管理者として、UI → API の経路を統一したいので、監査と制御が一貫して行える

#### 受入基準

1. WHEN Dify UI が Dify API を呼び出す THEN すべてのリクエストは APISIX 経由となる SHALL
2. WHEN リクエストが直通しようとする場合 THEN ネットワークレベルで遮断される SHALL
3. WHEN ログが出力される THEN UI からのリクエストも API リクエストとして一元的に記録される SHALL

## サービス別 URL 一覧


| サービス名            | 種別  | URL（例：テナント=contoso の場合）                      | 認証方式                             | 備考                                |
| ---------- | --- | ------------- | ------------- | ------------- |
| **Dify**         | UI  | `https://contoso-ui.aaa.com/dify/...`        | Cookie (oauth2-proxy + Keycloak) | SSE 対応あり                       |
|                  | API | `https://contoso-api.aaa.com/dify/v1/...`    | **Dify API Key**                 | APISIXではWAF/RateLimit/ログのみ、OIDCなし |
| **Parsing Tool** | UI  | `https://contoso-ui.aaa.com/parsing/...`     | Cookie (oauth2-proxy + Keycloak) | —                                 |
|                  | API | `https://contoso-api.aaa.com/parsing/v1/...` | **OIDC (JWT, Keycloak)**         | Bearer トークン必須                     |
| **認証基盤**         | UI  | `https://contoso-auth.aaa.com/realms/{env}/...`   | —                                | Keycloak 管理コンソール/認可エンドポイント        |

### ポイント

* UI は **`{tenant}-ui.aaa.com/{service}/...`** で統一
* API は **`{tenant}-api.aaa.com/{service}/v1/...`** で統一
* バージョンは API パス直下に `/v1` を置き、破壊的変更時のみ `/v2` へ昇格
* 認証方式を URL ごとに明確化（Cookie / OIDC JWT / Dify API Key）
* Keycloak は共通 `auth.aaa.com` ドメインにまとめる
* UI 向け Cookie が API へも送られてしまうリスクがあるため、UI: `dify/...`, API: `dify/api/v1/...` の区分けはしない。
