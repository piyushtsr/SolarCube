class ChecklistItemsController < ApplicationController
  before_action :require_organization, :require_job_role

  def create
    result = InstallationJob.transaction do
      @job = accessible_jobs.lock.find(params[:job_id])
      next :forbidden unless current_coordinator?
      next :locked unless @job.in_progress?

      @checklist_item = @job.checklist_items.build(checklist_item_params)
      @checklist_item.save ? :saved : :invalid
    end
    finish_checklist_write(result)
  end

  def update
    state = params[:state]
    result = InstallationJob.transaction do
      @job = accessible_jobs.lock.find(params[:job_id])
      @item = @job.checklist_items.lock.find(params[:id])
      next :locked unless @job.in_progress?
      next :invalid_state unless %w[complete pending].include?(state)

      @item.completed_at = state == "complete" ? (@item.completed_at || Time.current) : nil
      @item.save!
      :saved
    end

    respond_to do |format|
      format.html { finish_checklist_write(result) }
      format.turbo_stream do
        prepare_checklist_error(result) unless result == :saved
        render :update, status: result == :saved ? :ok : :unprocessable_content
      end
    end
  rescue ActiveRecord::RecordNotFound
    raise unless request.format.turbo_stream?

    render turbo_stream: turbo_stream.replace("job_detail", partial: "checklist_items/unavailable"), status: :not_found
  end

  private

  def finish_checklist_write(result)
    return head :forbidden if result == :forbidden
    return redirect_to job_path(@job), status: :see_other if result == :saved

    prepare_checklist_error(result)
    render "jobs/show", status: :unprocessable_content
  end

  def prepare_checklist_error(result)
    @checklist_error = case result
    when :locked then "Checklist items can only be changed while the job is in progress."
    when :invalid_state then "Choose Complete or Pending for the checklist item."
    end
    @checklist_item ||= @job.checklist_items.build
  end

  def checklist_item_params
    params.expect(checklist_item: [:title])
  end
end
