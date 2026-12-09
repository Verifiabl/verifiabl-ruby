# frozen_string_literal: true

require "base64"
require "fileutils"
require "verifiabl/issuer"

PAYSLIP = {
  external_id: "PAY-1002",
  pii: {
    employee_name: "Quinn Santos",
    ird_number: "***-***-***",
    position: "Senior Developer",
    department: "Engineering",
    employer_name: "Example Software Limited",
    account_number: "**-****-*******-**",
    account_name: "Q Santos",
    address: {lines: ["12 Example Street"], suburb: "Te Aro", city: "Wellington", postcode: "6011"}
  },
  non_pii: {
    period_start: "2026-04-06",
    period_end: "2026-04-19",
    payment_date: "2026-04-22",
    currency: "NZD",
    pay_cycle: "Fortnightly",
    tax_code: "M SL",
    employment_type: "Permanent",
    hours_paid: "80",
    gross: "3000.00",
    paye: "660.00",
    net: "2135.00",
    earnings: [
      {type: "ordinary", units: "76", rate: "37.50", amount: "2850.00"},
      {type: "overtime", units: "4", rate: "37.50", amount: "150.00"}
    ],
    student_loan: "100.00",
    kiwisaver_employee_deduction: "105.00",
    kiwisaver_employee_rate: "3.5",
    kiwisaver_employer_contribution: "105.00",
    esct: "18.37",
    leave_balances: {
      annual: {amount: "4", unit: "weeks"},
      sick: {amount: "10", unit: "days"}
    },
    ytd_gross: "3000.00",
    ytd_paye: "660.00"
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
prepared = Verifiabl::Issuer.prepare_new_zealand_v2_payslip(
  pii: PAYSLIP.fetch(:pii),
  payslip_non_pii: PAYSLIP.fetch(:non_pii),
  issued_at: Time.now.utc,
  key: issuer_encryption_key
)
# API-managed registration allocates its own reference. Do not replay an
# ambiguous failure as if prepared.verifiabl_reference were its idempotency key.
result = issuer.register_and_build_barcode(**prepared.api_managed_registration)

output_path = File.expand_path("output/api-managed-barcode.png", __dir__)
FileUtils.mkdir_p(File.dirname(output_path))

File.binwrite(output_path, Base64.strict_decode64(result.barcode.data))
puts "Registered #{result.verifiabl_reference} and wrote #{output_path}"
