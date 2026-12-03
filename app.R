library(shiny)
library(bslib)
library(dplyr)
library(readr)
library(ggplot2)
library(lubridate)
library(scales)

# Backend configuration
DEFAULT_SITE_ID <- Sys.getenv("DEFAULT_SITE_ID", "dot-lake")
MODEL_ALPHA <- 3.5

OBSERVATIONS_URL <- Sys.getenv(
  "OBSERVATIONS_CSV_URL",
  "https://raw.githubusercontent.com/allenbondurant/IceBuoys/main/data/licor_observations.csv"
)
FIELD_CAM_BASE_URL <- Sys.getenv(
  "FIELD_CAM_BASE_URL",
  "https://pub-6bd68a1316f24c5c88de17eef39f5a30.r2.dev"
)

site_config <- suppressMessages(
  readr::read_csv(
    "data/sites.csv",
    show_col_types = FALSE,
    col_types = cols(.default = col_character())
  )
)

sensor_config <- suppressMessages(
  readr::read_csv("data/sensor_config.csv", show_col_types = FALSE)
) %>%
  mutate(
    site_id = as.character(site_id),
    sensor_sn = as.character(sensor_sn),
    model_candidate = tolower(as.character(model_candidate)) %in% c("true", "1", "yes")
  )

ice_measurements <- readr::read_csv(
  "data/ice_measurements.csv",
  col_types = cols(site_id = col_character(), date = col_date(), thickness_cm = col_double(),
                   team = col_character(), note = col_character())
)

read_csv_source <- function(remote_url, local_path, cache_bust = TRUE) {
  source <- local_path
  if (nzchar(remote_url)) {
    separator <- if (grepl("?", remote_url, fixed = TRUE)) "&" else "?"
    source <- if (cache_bust) {
      paste0(remote_url, separator, "refresh=", floor(as.numeric(Sys.time()) / 300))
    } else {
      remote_url
    }
  }

  suppressMessages(
    readr::read_csv(source, show_col_types = FALSE, na = c("", "NA", "null"))
  )
}

read_camera_snapshot <- function(camera_slug) {
  if (is.na(camera_slug) || !nzchar(camera_slug)) return(tibble())

  manifest_url <- paste0(
    sub("/$", "", FIELD_CAM_BASE_URL),
    "/manifests/cameras/", camera_slug,
    "/latest.json?refresh=", floor(as.numeric(Sys.time()) / 300)
  )
  manifest <- jsonlite::fromJSON(manifest_url, simplifyVector = FALSE)
  item <- manifest$featured
  if (is.null(item) || is.null(item$objects$web$url)) return(tibble())

  tibble(
    image_id = as.character(item$id),
    timestamp_utc = lubridate::ymd_hms(item$captured_at_utc, tz = "UTC", quiet = TRUE),
    image_url = as.character(item$objects$web$url),
    original_url = as.character(item$objects$original$url),
    brightness = as.numeric(item$brightness),
    usable_daylight = isTRUE(item$usable_daylight)
  )
}

standardize_observations <- function(data) {
  required <- c(
    "logger_sn", "sensor_sn", "timestamp_utc", "data_type",
    "data_type_id", "value", "unit", "sensor_measurement_type"
  )
  missing <- setdiff(required, names(data))
  if (length(missing) > 0) {
    stop("Observation data is missing: ", paste(missing, collapse = ", "))
  }

  data %>%
    mutate(
      logger_sn = as.character(logger_sn),
      sensor_sn = as.character(sensor_sn),
      data_type_id = as.character(data_type_id),
      timestamp_utc = lubridate::ymd_hms(timestamp_utc, tz = "UTC", quiet = TRUE),
      value = as.numeric(value)
    ) %>%
    filter(!is.na(timestamp_utc), !is.na(value)) %>%
    left_join(sensor_config, by = c("sensor_sn", "sensor_measurement_type")) %>%
    mutate(
      display_name = coalesce(display_name, sensor_measurement_type),
      display_order = coalesce(display_order, 99)
    ) %>%
    arrange(timestamp_utc, display_order)
}

read_observations <- function() {
  live <- tryCatch(
    read_csv_source(OBSERVATIONS_URL, "data/licor_observations.csv"),
    error = function(e) tibble()
  )

  use_demo <- nrow(live) == 0
  data <- if (use_demo) {
    read_csv_source("", "data/demo_observations.csv", cache_bust = FALSE)
  } else {
    live
  }

  result <- standardize_observations(data)
  attr(result, "demo_data") <- use_demo
  result
}

to_celsius <- function(value, unit) {
  fahrenheit <- grepl("(^|[^a-z])f($|[^a-z])|fahrenheit", unit, ignore.case = TRUE)
  ifelse(fahrenheit, (value - 32) * 5 / 9, value)
}

theme_ice <- bslib::bs_theme(
  version = 5,
  bg = "#eef4f6",
  fg = "#17324d",
  primary = "#1f7898",
  base_font = bslib::font_google("Atkinson Hyperlegible")
)

ui <- fluidPage(
  theme = theme_ice,
  tags$head(
    tags$title("IceBuoys"),
    tags$style(HTML("
      body { background: #eef4f6; }
      .container-fluid { max-width: 1380px; padding: 0 24px 32px 24px; }
      .hero { background: linear-gradient(125deg, #12324a, #1f7898); color: white;
              padding: 22px 28px; margin: 0 -24px 20px -24px; }
      .hero-row { display: flex; align-items: flex-end; justify-content: space-between; gap: 18px; }
      .hero h1 { margin: 0; font-size: 2rem; font-weight: 750; }
      .hero p { margin: 4px 0 0 0; opacity: .9; }
      .hero-controls { display: flex; align-items: flex-end; justify-content: flex-end; gap: 18px; }
      .site-picker .form-group { margin-bottom: 0; }
      .site-picker label { display: block; color: white; font-size: .8rem; opacity: .88; margin-bottom: 3px; }
      .site-picker .selectize-control { margin-bottom: 0; }
      .site-picker .selectize-input { min-height: 36px; border: 0; box-shadow: none; }
      .updated { text-align: right; font-size: .88rem; opacity: .88; }
      .top-grid { display: grid; grid-template-columns: minmax(320px, .8fr) minmax(440px, 1.2fr);
                  gap: 18px; align-items: stretch; margin-bottom: 18px; }
      .dashboard-card { background: white; border-radius: 13px; padding: 18px 20px;
                        box-shadow: 0 3px 15px rgba(23,50,77,.08); }
      .dashboard-card h2 { font-size: 1.25rem; margin: 0 0 12px 0; font-weight: 720; }
      .thickness-card { display: flex; flex-direction: column; min-height: 390px; }
      .thickness-center { flex: 1; display: flex; flex-direction: column;
                          justify-content: center; align-items: center; text-align: center; }
      .ice-number { color: #17324d; font-size: clamp(4rem, 9vw, 7.5rem);
                    font-weight: 780; line-height: .95; letter-spacing: -.05em; }
      .ice-unit { color: #287271; font-size: 1.25rem; font-weight: 700; margin-top: 8px; }
      .ice-method { color: #62798a; font-size: .95rem; max-width: 430px; margin: 18px auto 0 auto; }
      .ice-detail { color: #62798a; font-size: .82rem; margin-top: 8px; }
      .camera-main { display: block; width: 100%; height: 315px; object-fit: contain;
                     background: #e5ecef; border-radius: 9px; }
      .camera-caption { color: #62798a; font-size: .86rem; margin: 9px 1px 0 1px; }
      .chart-card { margin-bottom: 0; }
      .chart-subtitle { color: #62798a; font-size: .9rem; margin: -5px 0 8px 0; }
      .demo-banner { background: #fff4ce; color: #654f00; border-radius: 9px;
                     padding: 9px 13px; margin-bottom: 16px; }
      @media (max-width: 900px) {
        .top-grid { grid-template-columns: 1fr; }
        .thickness-card { min-height: 310px; }
        .hero-row { align-items: flex-start; flex-direction: column; }
        .hero-controls { width: 100%; justify-content: space-between; }
        .updated { text-align: left; }
      }
      @media (max-width: 560px) {
        .container-fluid { padding: 0 12px 24px 12px; }
        .hero { margin-left: -12px; margin-right: -12px; padding: 18px; }
        .camera-main { height: 260px; }
      }
    "))
  ),
  div(
    class = "hero",
    div(
      class = "hero-row",
      div(h1("IceBuoys"), p(textOutput("site_name", inline = TRUE))),
      div(
        class = "hero-controls",
        div(
          class = "site-picker",
          selectInput(
            "site_id",
            "Monitoring site",
            choices = stats::setNames(site_config$site_id, site_config$site_name),
            selected = DEFAULT_SITE_ID,
            width = "220px"
          )
        ),
        div(class = "updated", uiOutput("last_updated"))
      )
    )
  ),
  uiOutput("data_mode_banner"),
  div(
    class = "top-grid",
    div(
      class = "dashboard-card thickness-card",
      h2("Calculated ice thickness"),
      uiOutput("ice_summary")
    ),
    div(
      class = "dashboard-card",
      h2("Latest site photo"),
      uiOutput("latest_camera_image"),
      uiOutput("latest_camera_details")
    )
  ),
  div(
    class = "dashboard-card chart-card",
    h2("Temperature and calculated ice thickness"),
    p(class = "chart-subtitle", "Temperature since September 1; calculated ice thickness is dashed and field measurements are diamonds."),
    plotOutput("combined_plot", height = "560px")
  )
)

server <- function(input, output, session) {
  all_observations <- reactivePoll(
    intervalMillis = 300000,
    session = session,
    checkFunc = function() floor(as.numeric(Sys.time()) / 300),
    valueFunc = read_observations
  )

  active_site <- reactive({
    selected_id <- input$site_id
    if (is.null(selected_id) || !nzchar(selected_id)) selected_id <- DEFAULT_SITE_ID
    selected <- site_config %>% filter(site_id == selected_id)
    validate(need(nrow(selected) == 1, "The selected site is not configured."))
    selected
  })

  site_sensor_config <- reactive({
    sensor_config %>%
      filter(site_id == active_site()$site_id[[1]]) %>%
      arrange(display_order)
  })

  site_timezone <- reactive({
    timezone <- active_site()$timezone[[1]]
    if (is.na(timezone) || !nzchar(timezone)) "America/Anchorage" else timezone
  })

  observations <- reactive({
    all_data <- all_observations()
    selected <- all_data %>%
      filter(logger_sn == as.character(active_site()$logger_sn[[1]]))
    attr(selected, "demo_data") <- attr(all_data, "demo_data")
    validate(need(nrow(selected) > 0, "No observations are available for this site."))
    selected
  })

  season_start <- reactive({
    latest_local_date <- as.Date(
      with_tz(max(observations()$timestamp_utc, na.rm = TRUE), site_timezone())
    )
    season_year <- if (month(latest_local_date) >= 9) {
      year(latest_local_date)
    } else {
      year(latest_local_date) - 1
    }
    as.Date(sprintf("%d-09-01", season_year))
  })

  output$site_name <- renderText(active_site()$site_name[[1]])

  output$last_updated <- renderUI({
    latest <- max(observations()$timestamp_utc, na.rm = TRUE)
    local_latest <- with_tz(latest, site_timezone())
    tagList(
      div("Latest sensor reading"),
      strong(format(local_latest, "%B %d, %Y at %I:%M %p"))
    )
  })

  output$data_mode_banner <- renderUI({
    if (isTRUE(attr(observations(), "demo_data"))) {
      div(class = "demo-banner", strong("Demo data are currently displayed."))
    }
  })

  temperature_data <- reactive({
    start_time <- as.POSIXct(season_start(), tz = site_timezone())
    configured <- site_sensor_config() %>%
      filter(grepl("temperature", sensor_measurement_type, ignore.case = TRUE))
    channel_levels <- configured$display_name

    observations() %>%
      filter(sensor_sn %in% configured$sensor_sn) %>%
      mutate(
        local_time = with_tz(timestamp_utc, site_timezone()),
        temp_c = to_celsius(value, unit),
        channel = factor(display_name, levels = channel_levels)
      ) %>%
      filter(local_time >= start_time, !is.na(channel))
  })

  daily_surface_temperature <- reactive({
    surface_sensor_sns <- site_sensor_config() %>%
      filter(model_candidate) %>%
      pull(sensor_sn)

    model_start <- as.Date(active_site()$default_model_start[[1]], format = "%Y-%m-%d")
    model_timezone <- if (is.na(model_start)) "UTC" else site_timezone()

    temperature_data() %>%
      filter(sensor_sn %in% surface_sensor_sns) %>%
      mutate(date = as.Date(local_time, tz = model_timezone)) %>%
      filter(is.na(model_start) | date >= model_start) %>%
      group_by(date, sensor_sn) %>%
      summarise(sensor_daily_mean_c = mean(temp_c, na.rm = TRUE), .groups = "drop") %>%
      group_by(date) %>%
      summarise(surface_daily_mean_c = mean(sensor_daily_mean_c, na.rm = TRUE), .groups = "drop") %>%
      arrange(date)
  })

  model_anchor <- reactive({
    anchor_date <- as.Date(active_site()$model_anchor_date[[1]], format = "%Y-%m-%d")
    if (is.na(anchor_date)) return(NULL)
    anchor <- ice_measurements %>%
      filter(site_id == active_site()$site_id[[1]], date == anchor_date,
             is.finite(thickness_cm), thickness_cm > 0)
    validate(need(nrow(anchor) == 1, "The model needs one valid measurement on its start date."))
    anchor
  })

  local_noon <- function(date) {
    as.POSIXct(format(date, "%Y-%m-%d 12:00:00"),
               format = "%Y-%m-%d %H:%M:%S", tz = site_timezone())
  }

  model_data <- reactive({
    anchor <- model_anchor()
    daily <- daily_surface_temperature()
    initial_cm <- 0
    if (!is.null(anchor)) {
      initial_cm <- anchor$thickness_cm[[1]]
      daily <- daily %>% filter(date > anchor$date[[1]])
    }

    result <- daily %>%
      mutate(
        daily_fdd = pmax(0, -surface_daily_mean_c),
        cumulative_fdd = cumsum(daily_fdd),
        calculated_thickness_cm = sqrt(initial_cm^2 + MODEL_ALPHA^2 * cumulative_fdd),
        plot_time = if (is.null(anchor)) as.POSIXct(date, tz = site_timezone()) + hours(12) else local_noon(date)
      )
    if (is.null(anchor) || nrow(result) == 0) return(result)
    bind_rows(
      tibble(date = anchor$date, daily_fdd = 0, cumulative_fdd = 0,
             calculated_thickness_cm = initial_cm, plot_time = local_noon(anchor$date)),
      result
    )
  })

  output$ice_summary <- renderUI({
    validate(need(any(site_sensor_config()$model_candidate), "Ice thickness is not configured for this site yet."))
    model <- model_data()
    validate(need(nrow(model) > 0, "Surface temperature data are unavailable."))
    current <- tail(model, 1)
    model_start <- active_site()$default_model_start[[1]]
    anchor <- model_anchor()
    surface_count <- site_sensor_config() %>%
      filter(model_candidate) %>%
      summarise(count = n_distinct(sensor_sn)) %>%
      pull(count)
    div(
      class = "thickness-center",
      div(class = "ice-number", number(current$calculated_thickness_cm, accuracy = 0.1)),
      div(class = "ice-unit", "centimeters"),
      p(
        class = "ice-method",
        HTML(sprintf(
          "Calculated with &alpha; = 3.5 using the daily average of %d ice-surface temperature sensor%s.",
          surface_count,
          if (surface_count == 1) "" else "s"
        ))
      ),
      if (!is.null(anchor)) div(
        class = "ice-detail",
        "Initialized from ", number(anchor$thickness_cm[[1]], accuracy = 0.1),
        " cm measured on ", format(anchor$date[[1]], "%B %d, %Y"), "."
      ),
      div(
        class = "ice-detail",
        number(current$cumulative_fdd, accuracy = 0.1),
        " accumulated freezing degree days",
        if (!is.na(model_start)) paste(" from", format(as.Date(model_start), "%B %d, %Y")),
        " through ",
        format(current$date, "%B %d, %Y")
      )
    )
  })

  output$combined_plot <- renderPlot({
    temperatures <- temperature_data()
    ice <- model_data()
    measurements <- ice_measurements %>%
      filter(site_id == active_site()$site_id[[1]], !is.na(date),
             is.finite(thickness_cm), date >= season_start()) %>%
      mutate(plot_time = as.POSIXct(
        format(date, "%Y-%m-%d 12:00:00"),
        format = "%Y-%m-%d %H:%M:%S", tz = site_timezone()
      ))
    validate(need(nrow(temperatures) > 0, "No temperature data are available after September 1."))

    temperature_upper <- max(temperatures$temp_c, na.rm = TRUE)
    temperature_upper <- max(5, temperature_upper)
    has_ice <- nrow(ice) > 0
    has_measurements <- nrow(measurements) > 0
    ice_upper <- max(c(0, ice$calculated_thickness_cm, measurements$thickness_cm), na.rm = TRUE)
    ice_scale <- if (is.finite(ice_upper) && ice_upper > 0) {
      ice_upper / temperature_upper
    } else {
      1
    }
    ice_breaks <- if (is.finite(ice_upper) && ice_upper > 0) {
      pretty(c(0, ice_upper), n = 5)
    } else {
      0
    }
    ice_breaks <- ice_breaks[ice_breaks >= 0]
    plot_end <- max(c(temperatures$local_time, ice$plot_time, measurements$plot_time), na.rm = TRUE)
    sensor_channels <- levels(droplevels(temperatures$channel))
    sensor_palette <- c("#334e68", "#168aad", "#db7c26", "#2a9d8f", "#d1495b", "#5c4d7d")
    sensor_colors <- stats::setNames(
      rep(sensor_palette, length.out = length(sensor_channels)),
      sensor_channels
    )
    series_colors <- if (has_ice) c(sensor_colors, "Calculated ice thickness" = "#7b2cbf") else sensor_colors
    if (has_measurements) series_colors <- c(series_colors, "Measured ice thickness" = "#912b65")

    ggplot(temperatures, aes(local_time, temp_c, color = channel)) +
      geom_hline(yintercept = 0, color = "#9aabb5", linetype = "dotted", linewidth = .6) +
      geom_line(linewidth = .72, alpha = .9, na.rm = TRUE) +
      (if (has_ice) geom_line(
        data = ice,
        aes(
          x = plot_time,
          y = calculated_thickness_cm / ice_scale,
          color = "Calculated ice thickness"
        ),
        inherit.aes = FALSE,
        linewidth = 1.35,
        linetype = "longdash",
        na.rm = TRUE
      )) +
      (if (has_measurements) geom_point(
        data = measurements,
        aes(x = plot_time, y = thickness_cm / ice_scale, color = "Measured ice thickness"),
        inherit.aes = FALSE,
        shape = 18,
        size = 4
      )) +
      scale_color_manual(
        values = series_colors,
        breaks = names(series_colors),
        drop = FALSE
      ) +
      scale_x_datetime(
        date_breaks = "2 weeks",
        date_labels = "%b %d",
        limits = c(
          as.POSIXct(season_start(), tz = site_timezone()),
          plot_end
        ),
        expand = expansion(mult = c(0, .01))
      ) +
      scale_y_continuous(
        name = "Temperature (°C)",
        sec.axis = if (has_ice || has_measurements) sec_axis(
          ~ . * ice_scale,
          name = "Ice thickness (cm)",
          breaks = ice_breaks
        ) else waiver()
      ) +
      labs(x = NULL, color = NULL) +
      theme_minimal(base_size = 12) +
      theme(
        legend.position = "top",
        legend.justification = "left",
        legend.box = "vertical",
        panel.grid.minor = element_blank(),
        axis.title.y.left = element_text(color = "#334e68", face = "bold"),
        axis.title.y.right = element_text(color = "#7b2cbf", face = "bold")
      )
  })

  camera_snapshot <- reactive({
    invalidateLater(300000, session)
    camera_slug <- active_site()$camera_slug[[1]]
    tryCatch(read_camera_snapshot(camera_slug), error = function(e) tibble())
  })

  output$latest_camera_image <- renderUI({
    snapshot <- camera_snapshot()
    if (nrow(snapshot) == 0) return(p("No camera image is available yet."))
    tags$a(
      href = snapshot$original_url[[1]],
      target = "_blank",
      tags$img(
        src = snapshot$image_url[[1]],
        class = "camera-main",
        alt = paste("Latest", active_site()$site_name[[1]], "camera image")
      )
    )
  })

  output$latest_camera_details <- renderUI({
    snapshot <- camera_snapshot()
    if (nrow(snapshot) == 0) return(NULL)
    local_time <- with_tz(snapshot$timestamp_utc[[1]], site_timezone())
    div(
      class = "camera-caption",
      strong(format(local_time, "%B %d, %Y at %I:%M %p")),
      br(),
      "Newest usable daylight image from the FieldCam R2 archive."
    )
  })
}

shinyApp(ui, server)
