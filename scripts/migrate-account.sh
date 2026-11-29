#!/usr/bin/env bash
# ==============================================================================
# migrate-account.sh — 新しい AWS アカウントに FlashBuy を一から構築する
#
# 旧アカウント（無料プラン期限切れ）から新アカウントへ移るときに 1 回だけ使う。
# 何度実行しても同じ結果になる（途中で失敗したら、そのまま再実行してよい）。
#
#   1. 認証の確認（aws login の一時認証情報を Terraform でも使えるようにする）
#   2. S3 バケット名にアカウント ID を付ける（S3 の名前は全アカウントで一意のため）
#   3. 旧アカウントの .terraform / ローカル state を退避
#   4. state（S3 バックエンド）を bootstrap
#   5. shared / auth / storage を apply
#   6. init_db.sql のデモユーザー UUID を新しい Cognito の sub に置き換え
#   7. spinup.sh で残り（data / lambda / compute / frontend / DB / monitoring）
#   8. storage の CORS に新しい CloudFront ドメインを入れて再 apply
#   9. GitHub Secret に登録する値を書き出す
#
# 使い方:
#   aws login                      # ブラウザで新アカウントを選ぶ
#   bash scripts/migrate-account.sh
# ==============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TF="$ROOT/terraform"
REGION="ap-southeast-2"
LOG="$ROOT/scripts/migrate-account.log"
SECRETS_OUT="$ROOT/scripts/migrate-account.github-secrets.txt"

exec > >(tee -a "$LOG") 2>&1
printf '\n######## %s 開始 ########\n' "$(date '+%Y-%m-%d %H:%M:%S')"

log()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
ok()   { printf '\033[1;32m[o] %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[!] %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31m[x] %s\033[0m\n' "$*" >&2; exit 1; }

tf() { local d="$1"; shift; terraform -chdir="$TF/$d" "$@"; }

tf_apply() {
  local d="$1" attempt
  shift
  for attempt in 1 2 3; do
    if tf "$d" apply -auto-approve -input=false "$@"; then return 0; fi
    [[ $attempt -lt 3 ]] && { warn "$d の apply が失敗。10 秒後に再試行（$attempt/3）"; sleep 10; }
  done
  return 1
}

# ------------------------------------------------------------------------------
# 0. 前提チェック
# ------------------------------------------------------------------------------
log "前提チェック"
for c in aws terraform docker go; do
  command -v "$c" >/dev/null || die "$c が見つかりません"
done
command -v pnpm >/dev/null || command -v corepack >/dev/null || die "pnpm も corepack もありません"
docker info >/dev/null 2>&1 || die "Docker が起動していません（OrbStack を起動してください）"
aws --version
terraform version | head -1
for d in data lambda compute monitoring storage; do
  [[ -f "$TF/$d/terraform.tfvars" ]] || die "$TF/$d/terraform.tfvars がありません"
done
ok "ツールはそろっています"

# ------------------------------------------------------------------------------
# 1. 認証
#    aws login の認証情報は CLI が自動で更新するが、Terraform（Go SDK）は
#    読めない場合がある。credential_process 経由のプロファイルを作り、
#    Terraform・aws CLI・docker login のすべてをそれで動かす。
# ------------------------------------------------------------------------------
log "認証の確認"
BASE_PROFILE="${BASE_PROFILE:-default}"
PROC_PROFILE="flashbuy-tf"
# このアカウントは指定リージョン以外の API がすべて拒否される（組織の SCP）。
# aws login の認証更新もプロファイルのリージョンに送られるため、合わせておく
aws configure set region "$REGION" --profile "$BASE_PROFILE"
aws configure set credential_process \
  "aws configure export-credentials --profile $BASE_PROFILE --format process" \
  --profile "$PROC_PROFILE"
aws configure set region "$REGION" --profile "$PROC_PROFILE"
export AWS_PROFILE="$PROC_PROFILE"
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)" \
  || die "認証できません。先に 'aws login' を実行してください"
CALLER="$(aws sts get-caller-identity --query Arn --output text)"
printf '  アカウント: %s\n  利用者    : %s\n' "$ACCOUNT_ID" "$CALLER"

if [[ "${YES:-}" != "1" ]]; then
  read -r -p "このアカウントに構築します。よろしいですか？ [y/N] " ans
  [[ "$ans" == "y" || "$ans" == "Y" ]] || die "中止しました"
fi

# ------------------------------------------------------------------------------
# 2. バケット名にアカウント ID を付ける
#    旧アカウントの flashbuy-terraform-state / flashbuy-images-dev は、
#    アカウント削除まで名前が使えないため。
# ------------------------------------------------------------------------------
log "バケット名をアカウント固有に変更"
STATE_BUCKET="flashbuy-terraform-state-$ACCOUNT_ID"
IMAGES_BUCKET="flashbuy-images-dev-$ACCOUNT_ID"

while IFS= read -r f; do
  perl -pi -e "s/flashbuy-terraform-state(?!-\\d)/$STATE_BUCKET/g" "$f"
done < <(grep -rl --include='*.tf' 'flashbuy-terraform-state' "$TF" | grep -v '/.terraform/')

for f in "$ROOT/frontend/src/services/request.ts" \
         "$ROOT/api/config-dev.yaml.example" "$ROOT/api/config-dev.yaml" "$ROOT/api/config-local.yaml"; do
  [[ -f "$f" ]] && perl -pi -e "s/flashbuy-images-dev(?!-\\d)/$IMAGES_BUCKET/g" "$f"
done
ok "state: $STATE_BUCKET / images: $IMAGES_BUCKET"

# ------------------------------------------------------------------------------
# 3. 旧アカウントの .terraform とローカル state を退避
#    （.terraform には旧バケットの backend 設定が残っている）
# ------------------------------------------------------------------------------
MARK="$TF/.migrated-$ACCOUNT_ID"
if [[ ! -f "$MARK" ]]; then
  log "旧アカウントの Terraform 作業ファイルを退避"
  BK="$HOME/flashbuy-old-account-backup-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$BK"
  for d in state shared auth storage data lambda compute frontend monitoring; do
    mkdir -p "$BK/$d"
    for x in .terraform terraform.tfstate terraform.tfstate.backup; do
      [[ -e "$TF/$d/$x" ]] && mv "$TF/$d/$x" "$BK/$d/"
    done
  done
  touch "$MARK"
  ok "退避先: $BK"
fi

# ------------------------------------------------------------------------------
# 4. state（S3 バックエンド）を bootstrap（このスタックだけ local backend）
# ------------------------------------------------------------------------------
log "apply: state（Terraform の state 置き場）"
tf state init -input=false >/dev/null
tf_apply state
ok "state 完了"

log "各スタックの backend を新しいバケットで初期化"
for d in shared auth storage data lambda compute frontend monitoring; do
  tf "$d" init -reconfigure -input=false >/dev/null
  ok "init: $d"
done

# ------------------------------------------------------------------------------
# 5. shared（GitHub OIDC）/ auth（Cognito）/ storage（画像 S3）
#    spinup.sh は「残してあるもの」としてこの 3 つを前提にしている
# ------------------------------------------------------------------------------
for d in shared auth storage; do
  log "apply: $d"
  tf_apply "$d"
  ok "$d 完了"
done

# ------------------------------------------------------------------------------
# 6. デモユーザーの UUID を新しい Cognito の sub に置き換える
#    users.id は Cognito の sub と一致している必要がある
# ------------------------------------------------------------------------------
log "init_db.sql のデモユーザー UUID を更新"
POOL_ID="$(tf auth output -raw user_pool_id)"
sub_of() {
  aws cognito-idp admin-get-user --user-pool-id "$POOL_ID" --username "$1" \
    --query "UserAttributes[?Name=='sub'].Value | [0]" --output text
}
NEW_USER_SUB="$(sub_of user@flashbuy.demo)"
NEW_ADMIN_SUB="$(sub_of admin@flashbuy.demo)"
SQL="$ROOT/api/init_db.sql"
OLD_USER_SUB="$(perl -0ne "print \$1 if /'([0-9a-f-]{36})',\\s*'user\@flashbuy\.demo'/" "$SQL")"
OLD_ADMIN_SUB="$(perl -0ne "print \$1 if /'([0-9a-f-]{36})',\\s*'admin\@flashbuy\.demo'/" "$SQL")"
[[ -n "$OLD_USER_SUB" && -n "$OLD_ADMIN_SUB" ]] || die "init_db.sql からデモユーザーの UUID を読めません"
perl -pi -e "s/\Q$OLD_USER_SUB\E/$NEW_USER_SUB/g; s/\Q$OLD_ADMIN_SUB\E/$NEW_ADMIN_SUB/g" "$SQL"
printf '  user : %s -> %s\n  admin: %s -> %s\n' "$OLD_USER_SUB" "$NEW_USER_SUB" "$OLD_ADMIN_SUB" "$NEW_ADMIN_SUB"
ok "UUID を更新しました"

# ------------------------------------------------------------------------------
# 7. 残りを spinup.sh で構築（data → lambda → compute → frontend → DB → monitoring）
# ------------------------------------------------------------------------------
log "spinup.sh を実行（20〜30 分）"
bash "$ROOT/scripts/spinup.sh"

# ------------------------------------------------------------------------------
# 8. 画像 S3 の CORS に新しい CloudFront ドメインを入れる
# ------------------------------------------------------------------------------
log "storage の CORS を新しい CloudFront に合わせる"
CF_DEV="$(tf frontend output -raw CLOUDFRONT_DOMAIN_DEV)"
CF_PROD="$(tf frontend output -raw CLOUDFRONT_DOMAIN_PROD)"
TFV="$TF/storage/terraform.tfvars"
perl -pi -e "s#https://[a-z0-9]+\.cloudfront\.net\", \# dev#https://$CF_DEV\", \# dev#; s#https://[a-z0-9]+\.cloudfront\.net\", \# prod#https://$CF_PROD\", \# prod#" "$TFV"
grep -n "cloudfront" "$TFV"
tf_apply storage
ok "CORS を更新しました"

# ------------------------------------------------------------------------------
# 9. GitHub Secret の値を書き出す（ARN / ID / バケット名。秘密情報は含まない）
# ------------------------------------------------------------------------------
log "GitHub Secret に登録する値"
role_arn() { aws iam get-role --role-name "$1" --query Role.Arn --output text; }
{
  echo "AWS_ROLE_ARN_DEV=$(role_arn github-actions-frontend-dev-role)"
  echo "AWS_ROLE_ARN_PROD=$(role_arn github-actions-frontend-prod-role)"
  echo "AWS_ROLE_ARN_API_DEV=$(role_arn github-actions-api-dev-role)"
  echo "AWS_ROLE_ARN_LAMBDA_DEV=$(role_arn github-actions-lambda-dev-role)"
  echo "AWS_ROLE_ARN_TF_PLAN=$(role_arn github-actions-terraform-plan-dev-role)"
  echo "S3_BUCKET_DEV=$(tf frontend output -raw S3_BUCKET_DEV)"
  echo "S3_BUCKET_PROD=$(tf frontend output -raw S3_BUCKET_PROD)"
  echo "CLOUDFRONT_DISTRIBUTION_ID_DEV=$(tf frontend output -raw CLOUDFRONT_DISTRIBUTION_ID_DEV)"
  echo "CLOUDFRONT_DISTRIBUTION_ID_PROD=$(tf frontend output -raw CLOUDFRONT_DISTRIBUTION_ID_PROD)"
  echo "CLOUDFRONT_DOMAIN_DEV=$CF_DEV"
  echo "CLOUDFRONT_DOMAIN_PROD=$CF_PROD"
} | tee "$SECRETS_OUT"

cat <<EOS

==============================================================================
新アカウント（${ACCOUNT_ID}）への構築が完了しました。

  デモ: https://$CF_DEV

残りの作業:
  - GitHub Secret の更新（値は ${SECRETS_OUT}）
  - アラーム通知（SNS）の確認メールのリンクをクリック
  - 変更したファイル（バケット名・init_db.sql の UUID 等）を commit
==============================================================================
EOS
