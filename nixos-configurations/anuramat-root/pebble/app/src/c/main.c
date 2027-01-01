// the fleet monitor: a list of the rows that the phone fetches (see ../../../rows.jq for their format), with a header
// per section; select shows a row in full
#include <pebble.h>

// between an answer and the next request, and until a request counts as unanswered
#define REFRESH_MS 5000
#define TIMEOUT_MS 15000
#define STATUS_HEIGHT 20

typedef struct {
  // starts with the row's kind
  char *text;
  char *note;
} Row;

static MenuLayer *s_menu;
static TextLayer *s_status;
static AppTimer *s_timer;
static bool s_waiting;

// the last answer, which the rows point into
static char *s_data;
static Row s_rows[400];
// the indices of the headers in s_rows, and of its end
static uint16_t s_sections[32];
static uint16_t s_section_count;

static Row *get_row(const MenuIndex *index) {
  return &s_rows[s_sections[index->section] + 1 + index->row];
}

// details

static Window *s_details;
static ScrollLayer *s_scroll;
static TextLayer *s_details_text;
// a copy, as the next answer replaces the rows
static char s_details_buffer[1024];

static void details_load(Window *window) {
  Layer *root = window_get_root_layer(window);
  GRect bounds = layer_get_bounds(root);
  s_scroll = scroll_layer_create(bounds);
  scroll_layer_set_click_config_onto_window(s_scroll, window);
  s_details_text = text_layer_create(GRect(4, 0, bounds.size.w - 8, 4000));
  text_layer_set_font(s_details_text, fonts_get_system_font(FONT_KEY_GOTHIC_24));
  text_layer_set_text(s_details_text, s_details_buffer);
  int height = text_layer_get_content_size(s_details_text).h + 8;
  text_layer_set_size(s_details_text, GSize(bounds.size.w - 8, height));
  scroll_layer_set_content_size(s_scroll, GSize(bounds.size.w, height));
  scroll_layer_add_child(s_scroll, text_layer_get_layer(s_details_text));
  layer_add_child(root, scroll_layer_get_layer(s_scroll));
}

static void details_unload(Window *window) {
  text_layer_destroy(s_details_text);
  scroll_layer_destroy(s_scroll);
}

// the list

static uint16_t get_num_sections(MenuLayer *menu, void *context) {
  return s_section_count;
}

static uint16_t get_num_rows(MenuLayer *menu, uint16_t section, void *context) {
  return s_section_count ? s_sections[section + 1] - s_sections[section] - 1 : 0;
}

static int16_t get_header_height(MenuLayer *menu, uint16_t section, void *context) {
  // without sections, the menu would still draw the first one's header
  return section < s_section_count ? 22 : 0;
}

static int16_t get_cell_height(MenuLayer *menu, MenuIndex *index, void *context) {
  return *get_row(index)->note ? 44 : 24;
}

static void draw_line(GContext *ctx, const char *text, const char *font, GRect box) {
  graphics_draw_text(ctx, text, fonts_get_system_font(font), box, GTextOverflowModeTrailingEllipsis,
                     GTextAlignmentLeft, NULL);
}

static void draw_header(GContext *ctx, const Layer *cell, uint16_t section, void *context) {
  GRect bounds = layer_get_bounds(cell);
  graphics_context_set_fill_color(ctx, GColorLightGray);
  graphics_fill_rect(ctx, bounds, 0, GCornerNone);
  graphics_context_set_text_color(ctx, GColorBlack);
  draw_line(ctx, s_rows[s_sections[section]].text + 1, FONT_KEY_GOTHIC_18_BOLD, GRect(4, -3, bounds.size.w - 8, 22));
}

static void draw_row(GContext *ctx, const Layer *cell, MenuIndex *index, void *context) {
  Row *row = get_row(index);
  int width = layer_get_bounds(cell).size.w - 8;
  bool muted = *row->text == '-';
  graphics_context_set_text_color(
      ctx, *row->text == '!' ? GColorDarkCandyAppleRed : muted ? GColorDarkGray : GColorBlack);
  draw_line(ctx, row->text + 1, muted ? FONT_KEY_GOTHIC_18 : FONT_KEY_GOTHIC_18_BOLD, GRect(4, -2, width, 22));
  graphics_context_set_text_color(ctx, GColorDarkGray);
  draw_line(ctx, row->note, FONT_KEY_GOTHIC_18, GRect(4, 18, width, 22));
}

static void select_click(MenuLayer *menu, MenuIndex *index, void *context) {
  if (!get_num_rows(menu, index->section, context)) return;
  Row *row = get_row(index);
  snprintf(s_details_buffer, sizeof(s_details_buffer), "%s\n\n%s", row->text + 1, row->note);
  window_stack_push(s_details, true);
}

// NULL hides it
static void set_status(const char *text) {
  static char buffer[64];
  snprintf(buffer, sizeof(buffer), "%s", text ? text : "");
  text_layer_set_text(s_status, buffer);
  layer_set_hidden(text_layer_get_layer(s_status), !text);
}

// splits the answer into s_rows and s_sections, in place
static void parse(const char *data) {
  free(s_data);
  s_data = malloc(strlen(data) + 1);
  strcpy(s_data, data);
  s_section_count = 0;
  uint16_t count = 0;
  for (char *p = s_data, *end; (end = strchr(p, '\x1e')) && count < ARRAY_LENGTH(s_rows); p = end + 1) {
    *end = '\0';
    char *note = strchr(p, '\x1f');
    *note = '\0';
    if (*p == '#') {
      if (s_section_count == ARRAY_LENGTH(s_sections) - 1) break;
      s_sections[s_section_count++] = count;
    }
    s_rows[count++] = (Row){.text = p, .note = note + 1};
  }
  s_sections[s_section_count] = count;
}

// asks the phone for the rows, until it answers

static void request(void *context) {
  if (s_waiting) set_status("no answer from the phone");
  s_waiting = true;
  s_timer = app_timer_register(TIMEOUT_MS, request, NULL);
  DictionaryIterator *message;
  if (app_message_outbox_begin(&message) == APP_MSG_OK) {
    dict_write_uint8(message, MESSAGE_KEY_REFRESH, 1);
    app_message_outbox_send();
  }
}

static void received(DictionaryIterator *message, void *context) {
  Tuple *rows = dict_find(message, MESSAGE_KEY_ROWS);
  Tuple *error = dict_find(message, MESSAGE_KEY_ERROR);
  if (rows) {
    parse(rows->value->cstring);
    menu_layer_reload_data(s_menu);
  }
  set_status(error ? error->value->cstring : NULL);
  s_waiting = false;
  app_timer_cancel(s_timer);
  s_timer = app_timer_register(REFRESH_MS, request, NULL);
}

static void window_load(Window *window) {
  Layer *root = window_get_root_layer(window);
  GRect bounds = layer_get_bounds(root);
  s_menu = menu_layer_create(bounds);
  menu_layer_set_callbacks(s_menu, NULL, (MenuLayerCallbacks){
    .get_num_sections = get_num_sections,
    .get_num_rows = get_num_rows,
    .get_header_height = get_header_height,
    .get_cell_height = get_cell_height,
    .draw_header = draw_header,
    .draw_row = draw_row,
    .select_click = select_click,
  });
  menu_layer_set_highlight_colors(s_menu, GColorCeleste, GColorBlack);
  menu_layer_set_click_config_onto_window(s_menu, window);
  layer_add_child(root, menu_layer_get_layer(s_menu));

  s_status = text_layer_create(GRect(0, bounds.size.h - STATUS_HEIGHT, bounds.size.w, STATUS_HEIGHT));
  text_layer_set_font(s_status, fonts_get_system_font(FONT_KEY_GOTHIC_14_BOLD));
  text_layer_set_text_alignment(s_status, GTextAlignmentCenter);
  text_layer_set_background_color(s_status, GColorBlack);
  text_layer_set_text_color(s_status, GColorWhite);
  layer_add_child(root, text_layer_get_layer(s_status));
  set_status("loading");
}

int main(void) {
  app_touch_navigation_enable(true);
  s_details = window_create();
  window_set_window_handlers(s_details, (WindowHandlers){.load = details_load, .unload = details_unload});
  Window *window = window_create();
  window_set_window_handlers(window, (WindowHandlers){.load = window_load});
  window_stack_push(window, true);

  app_message_register_inbox_received(received);
  app_message_open(app_message_inbox_size_maximum(), 64);
  // the phone sends the rows by itself once its side has started
  s_waiting = true;
  s_timer = app_timer_register(TIMEOUT_MS, request, NULL);
  app_event_loop();
}
