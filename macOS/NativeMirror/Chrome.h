#ifndef CONTINUITY_MIRROR_CHROME_H
#define CONTINUITY_MIRROR_CHROME_H

#include <SDL3/SDL.h>

void *continuity_chrome_create(SDL_Window *window);
void continuity_chrome_destroy(void *chrome);

#endif
