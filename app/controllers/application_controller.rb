class ApplicationController < ActionController::Base
  include Authentication
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  helper_method :current_organization, :current_coordinator?

  private

  def current_organization
    Current.user&.organization
  end

  def require_organization
    render "organizations/unassigned", status: :forbidden unless current_organization
  end

  def require_job_role
    render "organizations/role_required", status: :forbidden unless current_coordinator? || Current.user.technician?
  end

  def current_coordinator?
    Current.user&.coordinator?
  end

  def require_coordinator
    head :forbidden unless current_coordinator?
  end

  def accessible_jobs
    jobs = current_organization.installation_jobs
    current_coordinator? ? jobs : jobs.where(technician_id: Current.user.id)
  end
end
