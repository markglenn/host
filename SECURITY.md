# Security

Homeyard controls the Docker of a server, and with that the whole server. Please report security problems privately, so they can be fixed before others know about them.

## Report a problem

[Report it on GitHub](https://github.com/homeyardapp/homeyard/security/advisories/new). Only the maintainers can see it. Don't open a public issue.

Tell us:

  * The version of Homeyard, which is under Settings, *About*
  * Whether it runs in a container
  * How to cause the problem, and what someone could do with it

Leave out passwords and keys. For a problem in an app of the store, report it to the makers of that app, unless it comes from how Homeyard sets it up.

## Versions

Only the latest release gets security fixes.

## What to expect

These are known, and not problems by themselves:

  * Anyone who is logged in to Homeyard controls the server
  * Without HTTPS, others on the network can read what you send to Homeyard
  * Without HTTPS, browsers send the cookie of Homeyard to apps on the same name

Getting any of that control without logging in is a problem. So is an app, a catalog, a widget or a Compose file that can do more than Homeyard says.
