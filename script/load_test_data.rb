require "zlib"

abort "Expected isolated load-test storage" unless ENV["SOLARCUBE_LOAD_TEST"] == "1" && Rails.env.production?

case ARGV.fetch(0)
when "seed"
  abort "Expected no existing accounts or jobs" unless User.none? && InstallationJob.none?
  organization = Organization.create!(name: "Synthetic Load Test")
  password = SecureRandom.hex(30)
  coordinator = organization.users.create!(email_address: "coordinator@load.example", password: password, role: :coordinator)

  def sign_in(user, password, number)
    browser = ActionDispatch::Integration::Session.new(Rails.application)
    browser.host! "localhost"
    browser.remote_addr = "192.0.2.#{number}"
    browser.get("/session/new")
    csrf = Nokogiri::HTML(browser.response.body).at_css('meta[name="csrf-token"]')["content"]
    browser.post("/session", params: { email_address: user.email_address, password: password }, headers: { "X-CSRF-Token" => csrf })
    abort "Synthetic sign-in failed" unless browser.response.status == 303 && browser.cookies["session_id"].present?

    browser.cookies.to_hash.transform_values { |value| Rack::Utils.escape(value) }
  end

  users = Array.new(20) do |index|
    user = organization.users.create!(email_address: "tech#{index}@load.example", password: password, role: :technician)
    job = organization.installation_jobs.create!(customer_name: "Synthetic Load Customer #{index}", site_address: "100 Test Lane", technician: user)
    item = job.checklist_items.create!(title: "Verify the synthetic roof survey")
    { job: job.id, item: item.id, marker: job.customer_name, cookies: sign_in(user, password, index + 1) }
  end

  def png_chunk(type, data)
    [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N")
  end

  size = 384
  random = Random.new(42)
  pixels = Array.new(size) { "\x00".b + random.bytes(size * 3) }.join
  png = "\x89PNG\r\n\x1a\n".b
  png << png_chunk("IHDR", [size, size, 8, 2, 0, 0, 0].pack("NNCCCCC"))
  png << png_chunk("IDAT", Zlib.deflate(pixels))
  png << png_chunk("IEND", "")
  File.binwrite("/tmp/solarcube-load-photo.png", png)

  report_job = organization.installation_jobs.create!(customer_name: "Synthetic Handover", site_address: "100 Test Lane", status: :approved)
  report_job.checklist_items.create!(title: "Verify the synthetic roof survey", completed_at: Time.current)
  report_job.evidence_photos.attach(io: StringIO.new(png), filename: "synthetic.png", content_type: "image/png")

  fixtures = { users: users, report_job: report_job.id, report_cookies: sign_in(coordinator, password, 21) }
  File.write("/tmp/solarcube-load-fixtures.json", fixtures.to_json)
when "verify"
  expected = JSON.parse(STDIN.read)
  checksum = Digest::SHA256.file("/tmp/solarcube-load-photo.png").hexdigest
  expected.each do |record|
    job = InstallationJob.find(record.fetch("job"))
    item = job.checklist_items.find(record.fetch("item"))
    abort "Checklist state was not saved for job #{job.id}" unless item.completed_at? == record.fetch("completed")
    if record.fetch("checklist_saves").positive? && item.updated_at <= item.created_at
      abort "Checklist was never updated for job #{job.id}"
    end
    photos = job.evidence_photos_attachments.includes(:blob).to_a
    abort "Unexpected photo count for job #{job.id}" unless photos.size == record.fetch("uploads")
    abort "Stored photo bytes differ for job #{job.id}" unless photos.all? { |photo| Digest::SHA256.hexdigest(photo.download) == checksum }
  end
  puts "Verified saved checklist state and photo bytes on #{expected.size} separate jobs."
else
  abort "Expected seed or verify"
end
