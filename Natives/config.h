// Configuration macros

/* #undef CONFIG_RELEASE */

#if !(CONFIG_RELEASE)
# define CONFIG_RELEASE 0
#endif
 
#if CONFIG_RELEASE
# define CONFIG_TYPE "release"
#else
# define CONFIG_TYPE "development"
#endif

#define CONFIG_BRANCH "main"
#define CONFIG_COMMIT "dev"

#define CMC_MS_CLIENT_ID "83f53fbe-e649-4cab-b616-d443d4b121a5"

/* #undef CONFIG_CURSEFORGE_API_KEY */

#ifndef CONFIG_CURSEFORGE_API_KEY 
# define CONFIG_CURSEFORGE_API_KEY nil
#endif

