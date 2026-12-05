if Rails.env.development? && ENV["SOLARCUBE_DEMO"] == "1"
  staff = {
    "coordinator@solarcube.example" => :coordinator,
    "technician@solarcube.example" => :technician
  }

  if User.where(email_address: staff.keys).count < staff.size
    require "io/console"
    password = ENV["SOLARCUBE_DEMO_PASSWORD"].presence || IO.console&.getpass("Choose a password for the new demo accounts: ")
    abort "Provide a demo password at the prompt or via SOLARCUBE_DEMO_PASSWORD." if password.blank?
  end

  Organization.transaction do
    organization = Organization.find_or_create_by!(name: "SolarCube Demo Installer")

    staff.each do |email, role|
      user = User.find_or_initialize_by(email_address: email)
      if user.new_record?
        user.update!(organization: organization, role: role, password: password)
      elsif user.organization_id != organization.id || user.role != role.to_s
        raise "Demo email #{email} is already in use with different organization or role settings."
      end
    end

    job = organization.installation_jobs.find_or_initialize_by(
      customer_name: "Demo Rooftop Customer",
      site_address: "12 Sunrise Lane, Pune"
    )
    if job.new_record?
      job.save!
      ["Survey the roof", "Test the inverter", "Confirm system commissioning"].each do |title|
        job.checklist_items.create!(title: title)
      end
    end
  end

  puts "Demo installer ready. Sign in as #{staff.keys.join(' or ')}."
end
