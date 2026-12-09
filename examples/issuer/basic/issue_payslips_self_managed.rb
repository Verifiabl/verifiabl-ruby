# frozen_string_literal: true

require "base64"
require "fileutils"
require "verifiabl/issuer"

PAYSLIP = {
  external_id: "PAY-1001",
  pii: {
    employee_name: "Riley Moretti",
    position: "Senior Developer",
    department: "Engineering",
    employer_name: "Example Software Pty Ltd",
    employer_abn: "12 345 678 901",
    bsb: "062-000",
    account_number: "****5678",
    account_name: "R Moretti",
    address: {lines: ["12 Example St"], suburb: "Sydney", state_or_territory: "NSW", postcode: "2000"}
  },
  non_pii: {
    period_start: "2026-03-21",
    period_end: "2026-04-03",
    payment_date: "2026-04-04",
    currency: "AUD",
    pay_frequency: "fortnightly",
    employment_basis: "full_time",
    gross: "4153.85",
    taxable_gross: "3953.85",
    paygw: "911.00",
    net: "3077.35",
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
    reimbursements: "80.00",
    ytd_gross: "83077.00",
    ytd_paygw: "18220.00"
  }
}.freeze

issuer = Verifiabl::Issuer::Client.new(
  Verifiabl::Issuer::Configuration.new(
    environment: :sandbox,
    client_id: ENV.fetch("VERIFIABL_CLIENT_ID"),
    client_secret: ENV.fetch("VERIFIABL_CLIENT_SECRET")
  )
)

issuer_encryption_key = Base64.strict_decode64(
  ENV.fetch("VERIFIABL_ENCRYPTION_KEY_BASE64")
)
prepared = Verifiabl::Issuer.prepare_australian_v2_payslip(
  pii: PAYSLIP.fetch(:pii),
  payslip_non_pii: PAYSLIP.fetch(:non_pii),
  issued_at: Time.now.utc,
  key: issuer_encryption_key
)
# Persist prepared.registration and the binary ciphertext from
# prepared.barcode_parts(prepared.verifiabl_reference).fetch(:encrypted_pii)
# atomically before sending. Reuse both after a process restart.
result = issuer.register_non_pii(**prepared.registration)

barcode = Verifiabl::Issuer.build_barcode_svg(
  **prepared.barcode_parts(result.verifiabl_reference),
  environment: :sandbox
)

output_path = File.expand_path("output/self-managed-barcode.svg", __dir__)
FileUtils.mkdir_p(File.dirname(output_path))

File.write(output_path, barcode.svg)
puts "Registered #{result.verifiabl_reference} and wrote #{output_path}"
