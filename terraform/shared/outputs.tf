# terraform.yml（Terraform CI）の OIDC Role。GitHub の Secret に登録して使う
output "github_actions_terraform_plan_role_arn" {
  description = "PR で terraform plan を実行する GitHub Actions 用 Role ARN"
  value       = aws_iam_role.github_actions_terraform_plan.arn
}

# demo-schedule.yml（デモ環境の自動停止・起動）の OIDC Role
output "github_actions_demo_schedule_role_arn" {
  description = "平日の夜に環境を止め、朝に起動する GitHub Actions 用 Role ARN"
  value       = aws_iam_role.github_actions_demo_schedule.arn
}
