Rails.application.routes.draw do
  devise_for :users, controllers: { registrations: "users/registrations" }

  # email verification (technote.FEATURES.md): the 6-digit code
  # modal. The GET gate is the standalone wall for hard-gated (new)
  # accounts; the three POSTs serve both the gate and the soft modal
  # rendered in the app layout. require_email_verification! in
  # ApplicationController bounces hard-gated users here and EmailVerificationController
  # skips it, so these stay reachable while unverified.
  get "email_verification", to: "email_verification#gate", as: :email_verification_gate
  post "email_verification/verify", to: "email_verification#verify", as: :email_verification_verify
  post "email_verification/resend", to: "email_verification#resend", as: :email_verification_resend
  post "email_verification/email", to: "email_verification#update_email", as: :email_verification_update_email

  # Phase 9 — public read-only calendar share. The owner's public_token is
  # the capability: show renders the shared week, join books a ride onto the
  # visitor's own calendar. Both skip the Devise gate inside the controller.
  get "c/:token", to: "public_calendar#show", as: :public_calendar
  post "c/:token/join", to: "public_calendar#join", as: :public_calendar_join

  authenticated :user do
    root "routes#index", as: :authenticated_root
  end

  unauthenticated do
    root "pages#landing", as: :unauthenticated_root
  end

  resources :routes, except: %i[new] do
    member do
      patch :toggle_completed
      get :download
      post :save
      # Step 2 thumbnails: the browser's hidden MapLibre renderer captures a
      # route thumb and POSTs the PNG here (owner-only, idempotent).
      post :static_map
    end

    # technote.CLIMBS-RATING.md — reviews: create/update upsert one review
    # per user per route (the modal's Submit), index serves the "Load more"
    # pagination of the Reviews section as a Turbo Stream append.
    resources :route_reviews, only: %i[index create update], controller: :route_reviews
  end

  # My Map (technote.MYMAP-FEATURE.md) — the MapLibre page and its data
  # endpoints. All four sit behind the ApplicationController's default
  # Devise + email-verification gates: the page draws the user's own routes
  # (private included), the public query is narrowed to strict Phase 9
  # public visibility in SQL (Route.publicly_visible), and the location chip
  # only ever geocodes the signed-in viewer's own viewport center, so no
  # authorization decision can be bypassed from the client.
  get "map", to: "maps#show", as: :map
  get "map/routes/own", to: "maps#own_routes", as: :own_map_routes
  get "map/routes/public", to: "maps#public_routes", as: :public_map_routes
  get "map/routes/recommendations", to: "maps#recommendations", as: :recommendations_map_routes
  get "map/place_label", to: "maps#place_label", as: :map_place_label

  # Route Planner (technote.ROUTE-DRAW.md): segment calculations and editor
  # saves go through Rails — the frontend never reaches BRouter directly
  # (§10.4), and both actions sit behind the default sign-in +
  # email-verification gates. /planner/calculate is the single routing door
  # (PlannerController → Routing::BrouterClient); /planner/save persists the
  # editor state via Planner::RouteSaver; /planner/poi_images takes the POI
  # image upload and hands back the signed_id the save payload references.
  # /planner/state/:route_id serves the editor boot state of one owned route
  # (the /map?edit=ID payload as JSON) so the popup's Edit affordance boots
  # the planner in place — no full page reload.
  namespace :planner do
    post "calculate"
    post "save"
    post "poi_images", action: :upload_poi_image, as: :poi_images
    get "state/:route_id", action: :state, as: :state
  end

  # Public, tokenized GPX streaming for the gpx.studio embed. The signed_id
  # is the capability token and the response carries CORS headers, so the
  # embed (served from gpx.studio) can fetch the file without a session.
  # "OPTIONS is matched too: older Chrome builds with the Private Network Access flag preflight the loopback/dev-host fetch; current Chrome (LNA) does not preflight but gates the fetch behind a browser permission."
  match "gpx/:signed_id/*filename", to: "gpx_files#show", via: %i[get options], as: :gpx_file, format: false

  # Cacheable avatar serving (every .account-avatar__img: header chip,
  # calendar pips, account page). ActiveStorage's default blob URL redirects
  # to a 5-minute signed disk URL, so browsers re-requested the photo on
  # every page view; this endpoint streams the bytes itself under a year-long
  # immutable cache. Like the GPX route above, the signed_id is the
  # capability token: the public calendar renders the owner's avatar pip to
  # anonymous visitors, so the image must be fetchable without a session.
  # technote.IMG-PERFORMANCE.md: ?size=2x (default 1x) selects the Retina
  # variant; the response is the WebP derivative, not the original upload.
  get "avatars/:signed_id", to: "avatars#show", as: :user_avatar, format: false

  # Client-captured thumbnail: the browser renders the route with a hidden
  # MapLibre instance (app/javascript/map/route_thumb_capture.js) and POSTs
  # the PNG here, where it becomes the route's :static_map attachment. Same
  # contract as the avatar endpoint above for serving: ActiveStorage's
  # default blob URL redirects to a 5-minute signed disk URL, so
  # fragment-cached cards would re-request the image on every render; this
  # streams the derivative under a year-long immutable cache, keyed by the
  # blob's signed_id so a regenerated image rotates the URL. Public like the
  # GPX stream: thumbs render on the public calendar share to anonymous
  # visitors. ?size=2x (default 1x) selects the Retina variant.
  get "route_thumbs/:signed_id", to: "static_maps#show", as: :route_static_map, format: false

  resource :calendar, only: %i[show] do
    collection do
      post "allocate"
      patch "update_entry"
      patch "toggle_completed"
      delete "remove_entry"
      post "join"
      # Phase 0 capacity — lazy Turbo Frame body of the mobile routes list
      # (my view). A collection GET by design: /calendar/:username is routed
      # after this resource and must not be able to shadow it.
      get "routes_list", to: "calendars#mob_routes_list"
    end
  end

  # A friend's week view (Phase 7). GET-only and placed after the resource,
  # so it can never shadow the collection's POST/PATCH/DELETE actions.
  get "calendar/:username", to: "calendars#show", as: :friend_calendar

  # Friends directory (Phase 7 ships the read-only list; Phase 11 adds the
  # rich week cards, the Find friends popup and pending-request management).
  # Candidates is the popup's live search endpoint: it queries the whole user
  # base as you type, so the page itself never preloads every account.
  resources :friends, only: :index do
    collection do
      get :candidates
    end
  end

  # Pending friend requests (Phase 11): create sends a request from the Find
  # friends popup, update accepts an incoming one, destroy declines it.
  resources :friend_requests, only: %i[create update destroy]

  namespace :google_drive do
    get "connect"
    get "callback"
    get "files"
    post "import"
  end

  # Phase 12 — full account settings: profile/password editors, avatar
  # management and account deletion. The public-calendar share toggle
  # (Phase 9) keeps posting to #update.
  resource :account, only: %i[show update destroy], controller: :accounts do
    member do
      patch :password, to: "accounts#update_password"
      delete :avatar, to: "accounts#remove_avatar"
    end
  end

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # Render dynamic PWA files from app/views/pwa/*
  get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker
  get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
end
