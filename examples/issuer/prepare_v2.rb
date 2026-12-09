# frozen_string_literal: true

require "verifiabl/issuer"

AUSTRALIAN_PAYSLIP = {
  period_start: "2026-03-21", period_end: "2026-04-03", payment_date: "2026-04-04",
  currency: "AUD", pay_frequency: "fortnightly", employment_basis: "full_time",
  gross: "4153.85", taxable_gross: "3953.85", paygw: "911.00", net: "3077.35",
  earnings: [
    {type: "ordinary", amount: "3738.43"},
    {type: "paid_leave", leave_type: "other_paid_leave", units: "7.6", rate: "54.66", amount: "415.42"}
    ],
  salary_sacrifice: [{type: "super", amount: "200.00"}],
  deductions: [{type: "other_post_tax", amount: "45.50"}],
  superannuation: [
    {contribution_type: "superannuation_guarantee", amount: "498.46", rate: "12"},
    {contribution_type: "salary_sacrifice", amount: "200.00"}
    ],
  reimbursements: "80.00", ytd_gross: "83077.00", ytd_paygw: "18220.00"
}.freeze

NEW_ZEALAND_PAYSLIP = {
  period_start: "2026-04-06", period_end: "2026-04-19", payment_date: "2026-04-22",
  currency: "NZD", pay_cycle: "Fortnightly", tax_code: "M SL", employment_type: "Permanent",
  hours_paid: "80", gross: "3000.00", paye: "660.00", net: "2135.00",
  earnings: [
    {type: "ordinary", units: "76", rate: "37.50", amount: "2850.00"},
    {type: "overtime", units: "4", rate: "37.50", amount: "150.00"}
    ],
  student_loan: "100.00", kiwisaver_employee_deduction: "105.00", kiwisaver_employee_rate: "3.5",
  kiwisaver_employer_contribution: "105.00", esct: "18.37",
  leave_balances: {annual: {amount: "4", unit: "weeks"}, sick: {amount: "10", unit: "days"}},
  ytd_gross: "3000.00", ytd_paye: "660.00"
}.freeze

# Example: client is an authenticated Verifiabl::Issuer::Client; key is a
# 32-byte secret loaded from a secrets manager, never from source control.
def issue_prepared_v2(client, key)
  issued_at = Time.now.utc
  au = Verifiabl::Issuer.prepare_australian_v2_payslip(
    pii: {employee_name: "Example Employee", employer_name: "Example Software Pty Ltd"},
    payslip_non_pii: AUSTRALIAN_PAYSLIP,
    issued_at:, key:
  )
  # Atomically persist au.registration and
  # au.barcode_parts(au.verifiabl_reference).fetch(:encrypted_pii) before sending.
  # On restart, resend the same registration and render with the saved ciphertext.
  result = client.register_non_pii(**au.registration)
  barcode = Verifiabl::Issuer.build_barcode_svg(**au.barcode_parts(result.verifiabl_reference), environment: :sandbox)

  nz = Verifiabl::Issuer.prepare_new_zealand_v2_payslip(
    pii: {employee_name: "Example Employee", employer_name: "Example Software Limited"},
    payslip_non_pii: NEW_ZEALAND_PAYSLIP,
    issued_at:, key:
  )
  # The API-managed endpoint generates its own reference; do not replay an
  # ambiguous failure as though nz.verifiabl_reference were its idempotency key.
  api_managed = client.register_and_build_barcode(**nz.api_managed_registration)
  # For batches: client.register_non_pii_batch([au.registration.merge(external_id: "PAY-1")])
  # Pair each batch result with its own prepared.barcode_parts(result.verifiabl_reference).
  [barcode, api_managed]
end
