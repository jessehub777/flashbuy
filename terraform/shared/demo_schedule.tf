# ==============================================================================
# GitHub Actions 用 IAM Role（デモ環境の自動停止・起動 / demo-schedule.yml が使用）
#
# 役割: 平日の夜に環境を削除し（spindown.sh）、朝に作り直す（spinup.sh）。
#       RDS・VPC・ALB・IAM Role などを作成・削除するため、権限は広い。
#
# 使えるのは environment「demo-schedule」で動く Job だけ。
# この environment を使うのは demo-schedule.yml だけで、
# main ブランチの schedule / workflow_dispatch からしか起動しない。
#
# 構成の変更（新しいリソースの追加など）はこれまでどおり手元で apply する。
# CI に任せるのは「同じ構成を消す・作り直す」ことだけ。
# ==============================================================================

resource "aws_iam_role" "github_actions_demo_schedule" {
  name = "github-actions-demo-schedule-role"

  # spinup.sh は 30 分ほどかかるため、セッションを 2 時間まで延ばす
  max_session_duration = 7200

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRoleWithWebIdentity"
        Effect = "Allow"
        Principal = {
          Federated = aws_iam_openid_connect_provider.github.arn
        }
        Condition = {
          StringEquals = {
            "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
            "token.actions.githubusercontent.com:sub" = "repo:jessehub777@28582598/flashbuy@1317326878:environment:demo-schedule"
          }
        }
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "github_actions_demo_schedule_admin" {
  role       = aws_iam_role.github_actions_demo_schedule.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}
