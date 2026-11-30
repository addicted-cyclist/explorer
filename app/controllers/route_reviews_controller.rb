class RouteReviewsController < ApplicationController
  # technote.CLIMBS-RATING.md §2/§4 — the Reviews section's endpoints.
  #
  # Authorization follows the route detail page's own contract: reading
  # (index pagination) is allowed for anyone who can view the route (the
  # owner, an accepted friend, or a public-share visitor — hence the Devise
  # skip here, exactly like RoutesController#show); writing (create/update)
  # requires a signed-in user — the default Devise + email-verification
  # gates apply, so a guest opening the share's Rate button is bounced to
  # sign-in exactly like the public calendar's Join. One review per user
  # per route: create and update both upsert the caller's own row (the
  # unique DB index is the last line of defence). Reviews are family-wide:
  # every endpoint resolves the route's review family
  # (Route#review_family_route_ids), so a saved copy shows — and upserts —
  # the original's reviews while the tracks stay similar.
  PER_PAGE = 10

  skip_before_action :authenticate_user!, only: :index

  before_action :set_route
  before_action :set_viewable_route
  before_action :set_own_review, only: :create
  before_action :set_review_for_update, only: :update

  def index
    @reviews = paged_reviews

    respond_to do |format|
      format.turbo_stream
      format.html { redirect_to route_path(@route) }
    end
  end

  # Create is an upsert (§2.1: an existing review is edited, never
  # duplicated) — it lands on the caller's own row, creating it only when
  # there is none yet.
  def create
    @review = @own_review || @route.route_reviews.build(user: current_user)
    save_review
  end

  def update
    save_review
  end

  private

  def set_route
    @route = Route.find(params[:route_id])
  end

  # Read access mirrors RoutesController#set_viewable_route: the owner or
  # an accepted friend — or anyone while the route is publicly viewable.
  # Everyone else gets the same 404 the scoped finds produce; a guest is
  # bounced to sign-in.
  def set_viewable_route
    return if @route.user == current_user || @route.user.friends_with?(current_user)
    return if @route.publicly_viewable?

    raise ActiveRecord::RecordNotFound if user_signed_in?

    redirect_to new_user_session_path
  end

  # The caller's existing review anywhere in the route's review family, if
  # any — create edits it instead of duplicating (technote §2.1: "edit
  # their existing review rather than create a duplicate"), wherever in the
  # family it was first written: one review per user per ride.
  def set_own_review
    @own_review = RouteReview.find_by(user: current_user, route_id: @route.review_family_route_ids)
  end

  # Update only ever touches the caller's own review row, found anywhere in
  # the route's review family (a review written on the original stays
  # editable from a saved copy): a forged id for someone else's review (or
  # an unknown one) is a 404, never a write.
  def set_review_for_update
    @review = RouteReview.find_by(id: params[:id], user: current_user,
                                  route_id: @route.review_family_route_ids)
    raise ActiveRecord::RecordNotFound unless @review
  end

  def save_review
    @review.assign_attributes(review_params)

    if @review.save
      # The save stream re-renders the reviews section (aggregates + first
      # page) and the header chip alongside the modal.
      @rating_summary = @route.rating_summary
      @reviews = fresh_reviews
      respond_to do |format|
        format.turbo_stream { render :save }
        format.html { redirect_to route_path(@route), notice: "Review saved." }
      end
    else
      # The modal stays open client-side (the 422 stream re-renders it with
      # force_open, errors inline and the submitted values kept).
      respond_to do |format|
        format.turbo_stream { render :save, status: :unprocessable_entity }
        format.html { redirect_to route_path(@route), alert: "Could not save review." }
      end
    end
  end

  def review_params
    params.require(:route_review).permit(:scenery_rating, :traffic_rating, :surface_rating,
                                         :review_text, :bike_name)
  end

  def paged_reviews
    page = [ params[:page].to_i, 1 ].max
    RouteReview.where(route_id: @route.review_family_route_ids)
               .includes(user: { avatar_attachment: :blob })
               .order(created_at: :desc)
               .offset((page - 1) * PER_PAGE)
               .limit(PER_PAGE + 1) # one past the page: is there a next page?
  end

  # The first reviews page as the section renders it on a fresh load —
  # used by the save stream so the refreshed section matches the show view.
  def fresh_reviews
    RouteReview.where(route_id: @route.review_family_route_ids)
               .includes(user: { avatar_attachment: :blob })
               .order(created_at: :desc)
               .limit(PER_PAGE + 1)
  end
end
