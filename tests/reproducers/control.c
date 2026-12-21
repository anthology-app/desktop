// ASan/LSan control with no Anthology or mpv code.
#include <adwaita.h>

static int frames;

static gboolean tick(GtkWidget *widget, GdkFrameClock *clock, gpointer data) {
    if (++frames == 30) {
        g_main_loop_quit(data);
        return G_SOURCE_REMOVE;
    }
    gtk_widget_queue_draw(widget);
    return G_SOURCE_CONTINUE;
}

int main(void) {
    adw_init();
    GtkWidget *window = adw_window_new();
    GtkWidget *clamp = adw_clamp_new();
    GtkWidget *group = adw_preferences_group_new();
    GtkWidget *row = adw_switch_row_new();
    adw_preferences_row_set_title(ADW_PREFERENCES_ROW(row), "Hardware Decoding");
    const char *detail = "Use the graphics processor when available";
    adw_action_row_set_subtitle(ADW_ACTION_ROW(row), detail);
    gtk_accessible_update_property(GTK_ACCESSIBLE(row), GTK_ACCESSIBLE_PROPERTY_DESCRIPTION, detail, -1);
    adw_preferences_group_add(ADW_PREFERENCES_GROUP(group), row);
    GtkWidget *menu = gtk_menu_button_new();
    GtkWidget *popover = gtk_popover_new();
    gtk_popover_set_child(GTK_POPOVER(popover), gtk_label_new("Menu"));
    gtk_menu_button_set_popover(GTK_MENU_BUTTON(menu), popover);
    adw_preferences_group_add(ADW_PREFERENCES_GROUP(group), menu);
    adw_preferences_group_add(ADW_PREFERENCES_GROUP(group), gtk_gl_area_new());
    adw_clamp_set_child(ADW_CLAMP(clamp), group);
    adw_window_set_content(ADW_WINDOW(window), clamp);
    gtk_window_set_default_size(GTK_WINDOW(window), 460, 360);
    GMainLoop *loop = g_main_loop_new(NULL, FALSE);
    gtk_widget_add_tick_callback(window, tick, loop, NULL);
    gtk_window_present(GTK_WINDOW(window));
    g_main_loop_run(loop);
    gtk_window_destroy(GTK_WINDOW(window));
    g_main_loop_unref(loop);
    return 0;
}
