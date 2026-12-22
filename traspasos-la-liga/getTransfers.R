# Cargar las librerías necesarias.
# worldfootballR se usa para saber qué equipos jugaron en La Liga cada temporada.
# rvest se usa para leer las tablas de traspasos de Transfermarkt.
# tidyverse es una colección de paquetes para la manipulación y visualización de datos.
library(worldfootballR)
library(rvest)
library(tidyverse)

# --- EXTRACCIÓN DE DATOS ---

# Devuelve las llegadas de un equipo en una temporada (las dos ventanas de fichajes).
#
# Sustituye a `worldfootballR::tm_team_transfers()`, que ya no se mantiene: falla si
# un fichaje tiene varias notas en el precio y hace cuatro peticiones por equipo.
get_arrivals <- function(team_url) {
  page <- read_html(str_replace(team_url, "startseite", "transfers"))
  boxes <- html_elements(page, ".box")
  titles <- map_chr(boxes, \(box) str_squish(html_text(html_element(box, "h2"))))
  arrivals <- boxes[which(titles == "Arrivals")]
  stopifnot(length(arrivals) == 1)

  rows <- html_elements(
    arrivals,
    xpath = ".//div[contains(@class, 'responsive-table')]//table[contains(@class, 'items')]/tbody/tr"
  )
  # El tercer enlace de la celda del club de origen es su nombre
  club <- map(rows, \(row) html_elements(row, ".inline-table a")) |>
    map(\(links) if (length(links) >= 3) links[[3]] else NULL)

  tibble(
    team_name = str_squish(html_text(html_element(page, "h1"))),
    team_id = str_extract(team_url, "(?<=verein/)\\d+"),
    player_name = map_chr(rows, \(row) html_text2(html_element(row, ".hauptlink a"))),
    club_2 = map_chr(club, \(a) if (is.null(a)) NA else html_text2(a)),
    club_2_id = map_chr(club, \(a) if (is.null(a)) NA else str_extract(html_attr(a, "href"), "(?<=verein/)\\d+")),
    # Liga del club de origen esa temporada
    league_2 = map_chr(rows, \(row) html_text2(html_element(row, ".flaggenrahmen + a"))),
    transfer_notes = map_chr(rows, \(row) str_squish(html_text(html_element(row, ".rechts a")))),
    is_loan = str_detect(coalesce(transfer_notes, ""), regex("loan", ignore_case = TRUE))
  )
}

# Temporadas que se quieren obtener (2017 es la 2017/18).
years <- c(2017:2024)
# Los datos en bruto de cada temporada se guardan aquí. Si la descarga se corta,
# al volver a lanzar el script solo se piden las temporadas que falten.
raw_dir <- "datos_brutos"
dir.create(raw_dir, showWarnings = FALSE)

# Iterar sobre cada año para descargar los datos de traspasos.
descargas <- 0
for (year in years) {
  raw_file <- file.path(raw_dir, str_glue("traspasos_{year}.rds"))
  if (file.exists(raw_file)) next

  # Pausa de 2 minutos entre temporadas para no sobrecargar el servidor.
  if (descargas > 0) Sys.sleep(120)
  descargas <- descargas + 1

  # Imprimir mensaje de progreso en la consola.
  cat(str_glue("\n{format(Sys.time(), '%H:%M')} Empezando el año {year}...\n\n"))

  # Obtener las URLs de los equipos que jugaron en La Liga ese año.
  team_urls <- tm_league_team_urls(country_name = "Spain", start_year = year)
  stopifnot(length(team_urls) == 20)

  # Descargar los traspasos de cada equipo, uno cada 5 segundos.
  transfers <- map(team_urls, \(url) {
    Sys.sleep(5)
    get_arrivals(url)
  })

  # Se guarda una lista con un data frame por equipo.
  saveRDS(transfers, raw_file)
  cat(str_glue("\nGuardado {raw_file}: {length(transfers)} equipos, {sum(map_int(transfers, nrow))} filas\n\n"))
}

# Unir los datos de todas las temporadas, con el año de cada una.
all_transfers_data <- map(years, \(year) {
  readRDS(file.path(raw_dir, str_glue("traspasos_{year}.rds"))) |>
    bind_rows() |>
    mutate(year = year)
}) |>
  bind_rows()

# --- LIMPIEZA Y TRANSFORMACIÓN DE DATOS ---

# Filtrar para quedarse solo con las llegadas desde otros equipos de LaLiga.
#
# No hay que filtrar por la liga del equipo que ficha: `team_urls` ya son solo los
# de Primera de cada año. La liga que da worldfootballR es la que tiene el equipo
# HOY, y usarla dejaba fuera las llegadas a todos los que bajaron después.
spainTransfers <- all_transfers_data |>
  filter(league_2 == "LaLiga") |>
  # Excluir los registros que son "Fin de cesión" (End of loan) para no contarlos como nuevos traspasos.
  filter(
    str_detect(transfer_notes, "End of loan", negate = TRUE) |
      is.na(transfer_notes)
  )

# Crear un diccionario para normalizar los nombres de los equipos.
# Esto soluciona inconsistencias como "Athletic" vs "Athletic Bilbao".
teamsDict <- unique(c(spainTransfers$team_name, spainTransfers$club_2)) |>
  as_tibble() |>
  rename(og = value) |>
  mutate(
    new = case_when(
      og == "Athletic" ~ "Athletic Bilbao",
      og == "Athletic Club" ~ "Athletic Bilbao",
      og == "Atlético" ~ "Atlético de Madrid",
      og == "Celta" ~ "Celta de Vigo",
      og %in% c("Deportivo A Coruña", "Dep. A Coruña") ~ "Dep. La Coruña",
      og == "Real Valladolid CF" ~ "Real Valladolid",
      og == "Atlético Madrid" ~ "Atlético de Madrid",
      og == "Barcelona" ~ "FC Barcelona",
      og == "Getafe" ~ "Getafe CF",
      og == "Girona" ~ "Girona FC",
      og == "Levante" ~ "Levante UD",
      og == "RCD Espanyol Barcelona" ~ "Espanyol",
      og == "Real Betis Balompié" ~ "Real Betis",
      og == "Betis" ~ "Real Betis",
      og == "Alavés" ~ "Deportivo Alavés",
      og == "Villarreal" ~ "Villarreal CF",
      og == "Valencia" ~ "Valencia CF",
      TRUE ~ og
    )
  )

# Obtener la lista final de nombres de equipos ya normalizados.
laLigaTeams <- unique(teamsDict$new)

# Aplicar la normalización de nombres al data frame de traspasos.
# Se hace un left_join para reemplazar los nombres originales en la columna 'team_name'.
spainTransfers <- spainTransfers |>
  left_join(teamsDict, by = c("team_name" = "og")) |>
  select(-team_name) |>
  rename(team_name = new) |>
  # Se repite el proceso para la columna 'club_2'.
  left_join(teamsDict, by = c("club_2" = "og")) |>
  select(-club_2) |>
  rename(club_2 = new)

# --- AGREGACIÓN Y CREACIÓN DE LA MATRIZ FINAL ---

# Contar el número de traspasos y cesiones entre cada par de equipos.
transfers <- spainTransfers |>
  summarise(count = n(), .by = c("team_name", "is_loan", "club_2")) |>
  # Pivotar la tabla para tener columnas separadas para cesiones (loans) y traspasos (transfers).
  pivot_wider(
    names_from = is_loan,
    values_from = count,
    values_fill = 0
  ) |>
  # Renombrar columnas para mayor claridad.
  rename(
    loans = `TRUE`,
    transfers = `FALSE`,
    team_1 = team_name,
    team_2 = club_2
  ) |>
  # Calcular el total de movimientos (traspasos + cesiones).
  mutate(
    totals = transfers + loans
  )

# Crear una matriz completa con todas las combinaciones posibles de equipos.
transfers_matrix <- expand.grid(
  origen = laLigaTeams,
  destino = laLigaTeams,
  stringsAsFactors = FALSE
) |>
  # Unir los datos de traspasos a la matriz completa.
  left_join(transfers, by = join_by(destino == team_1, origen == team_2)) |>
  as_tibble() |>
  # Filtrar para eliminar las filas donde un equipo se traspasa a sí mismo.
  filter(origen != destino)

# --- EXPORTACIÓN DE DATOS ---

# Guardar la matriz de traspasos en un archivo CSV.
# Los valores NA (equipos sin traspasos entre ellos) se reemplazan por "0".
write_csv(transfers_matrix, "transfers_matrix.csv", na = "0")
