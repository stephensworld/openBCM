/***************************************************************

  BayCom(R)        Packet-Radio fuer IBM PC

  OpenBCM-Mailbox

  -------------------
  HTTP-Server for BCM   Reference: RFC 1945
  -------------------

  Copyright (C)       Florian Radlherr
                      Taubenbergstr. 32
                      83627 Warngau

  Alle Rechte vorbehalten / All Rights Reserved

 ***************************************************************/

//19980115 OE3DZW utcoffset -> ad_timezone, increased expire by 800s
//19980329 OE3DZW fixed send
//19980428 OE3DZW fixed conversion of to/subject
//19980505 OE3DZW l baybox -30 statt st l in Leiste, logout als
//                remove cookie, "home" statt back
//19980525 DG9MHZ added support for MS IE ;-((( (fixed parser bug)
//19980916 OE3DZW added signature
//19981013 OE3DZW added debug output to find bug in http-post (send mails)
//1999xxxx Jan    cleaned up HTML syntax, better noframe support, 7+ download
//19991122 Jan    fixed HTTP version determination, fixed send contents parsing
//                large security fixes, clean-up
//19991211 Jan    read is now normal cmd, longer expire
//19991212 Jan    removed "Go back" link, was pointing back to /command
//                which is not what we want to have in bottom frame
//20000108 OE3DZW fixed (twice) protocol-check of http
//20000115 Jan    removed obsolete HTTP/0.9 for good, most WWW servers (Apache)
//                don't care about HTTP version
//20021205 DH8YMB createlogin if m.guestcall & _GUEST hinzu, some other changes
//20021208 DH8YMB Login-Callsign in ROT
//20021212 DH8YMB Guestcall-Fehlermeldung hinzu
//20030101 hpk    in the CB-BCNNET login-concept: if user is
//                HTTP-Authenticated, logintype will be set to 1 (full-login)
//20050401 DH8YMB added frameless CSS Style
//20261205 DL4STE added modern responsive surface (HTTP-Surface 4),
//                mobile friendly, dark mode, no JavaScript, optional
//                login cookie (init.bcm: httpcookie), config files
//                http/modern.css, http/modernmenu.txt, http/modernhome.html
//20261205 DL4STE added "Aurora" design (HTTP-Surface 5), http/aurora.css
//20261205 DL4STE added "Klar" design (HTTP-Surface 6), http/klar.css

#include "baycom.h"
#include "http_modern.h"
#include "http_aurora.h"
#include "http_klar.h"
#define BGCOL "\"#FFFFFF\""
#define HTTPSIGSTR "OBCMHTTPD"
// internal number of the modern surface (user setting "a ht 4")
#define HTTP_MODERN 3
// internal number of the "Aurora" design (user setting "a ht 5")
#define HTTP_AURORA 4
// internal number of the "Klar" design (user setting "a ht 6")
#define HTTP_KLAR 5
#define IS_MODERN(s) ((s) == HTTP_MODERN || (s) == HTTP_AURORA || (s) == HTTP_KLAR)

// Anmeldung per Formular (statt Passwortfenster des Browsers) ist aktiv,
// wenn die moderne Oberflaeche Vorgabe ist und Cookies erlaubt sind.
// Nur so funktioniert "Abmelden" zuverlaessig.
void generate_legal_pages (void);
static int modern_formlogin (void)
{
  return IS_MODERN(m.defhttpsurface) && m.httpcookie;
}

//define this if you want files under bcm/http/ to be accessible without pw
//increases possibility of security-hole in something world-open
//#define FILES_WITHOUT_PW

/*---------------------------------------------------------------------------*/

class httpd
{
public:
  httpd (void);
  ~httpd (void);
  void start_http (char *name);

private:
  // data
  char signature[sizeof(HTTPSIGSTR)];
  enum { GET, HEAD, POST } method;
  enum { NONE, BIN, TXT, GIF, JPG, WAV, CSS, PNG, ICO, SVG } _mimetype;
  char uri[200];
  char login[CALLEN+1];
  char cookie_login[CALLEN+1];
  char pw[NAMELEN+1];
  char cookie_pw[NAMELEN+1];
  char guestpw[NAMELEN+5];
  int  status;
  int  logout;
  int  userlogin, guestlogin;
  int  pcbrowser;   // Windows-/Linux-PC laut User-Agent
  int  appclient;   // Kopfzeile X-BCM-Client: Programm will Textausgabe
  char sysopanswer[80]; // Kopfzeile X-BCM-Sysop: Antwort auf die Abfrage
  int  guestview;   // Ansicht des Gastes fuer diese Sitzung (Cookie), 0=keine
  int  setview;     // >= 0: Sitzungs-Cookie "bcmview" setzen/loeschen
  char file[80];
  char userpass[50];
//  char referer[100];
  char host[100];
  long contentlength;
  char *content;
  int nocookie;
  int logoutmark;      // cookie "<boxname>=-": user has logged out
  int formlogin;       // login via form of the modern surface
  int publicfile;      // file that is served without login
  int mimetype;
  int httpsurface;
//  user_t uu;

  // methods
  char *ht_time (time_t tt);
  void generate_css (void);
  void base64bin (char *in, char *out, int maxlen);
  void get_authorization (char *buf, int cookie);
  void get_contentlength (char *buf);
  void get_field (char *buf, char *dest, unsigned maxlen);
//  void form_referer(void);
  void get_request (void);
  void get_postarea (char *tag, char *out, int max, unsigned wrap = 0);
  void put_header (char *title);
  void put_homepage (char *cmd);
  void put_css_footer (void);
  void put_frame (void);
  void put_sendform (char *to, char *lt, char *subj, char *read);
  void put_createlogin (char *createlogin, char *createpw);
  // modern surface
  void generate_modern_css (void);
  int  is_guest (void);
  void put_modern_head (char *title);
  void put_modern_homepage (void);
  void put_modern_footer (void);
  void put_modern_error (char *phrase);
  void put_modern_sendform (char *to, char *lt, char *subj, char *read);
  void put_modern_createlogin (char *createlogin, char *createpw);
  void put_modern_loginform (void);
  void put_modern_legal_links (void);
  void pick_surface (void);
  void put_design_links (const char *target, int rows = 0);
  void put_login_redirect (void);
  void read_content (void);
//  void postmsg (char *in, char *out, int outlen);
};

/*---------------------------------------------------------------------------*/

httpd::httpd (void)
//*************************************************************************
//
//  Initialization
//
//*************************************************************************
{
  strcpy(signature, HTTPSIGSTR);
}

/*---------------------------------------------------------------------------*/

httpd::~httpd (void)
//*************************************************************************
//
//  Deinitialization
//
//*************************************************************************
{
  if (strcmp(signature, HTTPSIGSTR))
    trace(fatal, "httpd", "sig broken");
}

/*---------------------------------------------------------------------------*/

char *httpd::ht_time (time_t ut)
//*************************************************************************
//
//  Gibt RFC-Datum als String zurueck
//
//*************************************************************************
{
  return datestr(ut - ad_timezone(), 18); // UTC RFC-Date
}

/*---------------------------------------------------------------------------*/

void httpd::generate_css (void)
//*************************************************************************
//
// Generiert die default CSS-Style Datei
//
//*************************************************************************
{
  FILE *cssfile = NULL;
  FILE *backfile = NULL;

   if ((cssfile = s_fopen("http/style.css", "srt")) != NULL) {}
   else
   {
    cssfile = s_fopen("http/style.css", "sat"); //schreibend oeffnen
    fputs("/* Schriftstil, Abstaende */\n", cssfile);
    fputs("body\n", cssfile);
    fputs("{\n", cssfile);
    fputs("margin-top:8px;\n", cssfile);
    fputs("margin-left:8px;\n", cssfile);
    fputs("margin-right:8px;\n", cssfile);
    fputs("margin-bottom:8px;\n", cssfile);
    fputs("color:black;\n", cssfile);
    fputs("background-color:#ffffff;\n", cssfile);
    backfile = s_fopen("http/back.jpg", "srt");
    if (backfile)
    {
      s_fclose(backfile);
      fputs("background-image:url(back.jpg);\n", cssfile);
    }
    fputs("font-family:verdana,arial;\n", cssfile);
    fputs("font-size: 10pt;\n", cssfile);
    fputs("}\n", cssfile);
    fputs("table,tr,td\n", cssfile);
    fputs("{\n", cssfile);
    fputs("color:black;\n", cssfile);
    fputs("font-family:verdana,arial;\n", cssfile);
    fputs("font-size: 10pt\n", cssfile);
    fputs("}\n", cssfile);
    fputs("/* Scrollleiste Internet Explorer ab v5.5 */\n", cssfile);
    fputs("body\n", cssfile);
    fputs("{\n", cssfile);
    fputs("scrollbar-arrow-color:#808080;\n", cssfile);
    fputs("scrollbar-base-color:white;\n", cssfile);
    fputs("scrollbar-highlight-color:#808080;\n", cssfile);
    fputs("scrollbar-shadow-color:#000000;\n", cssfile);
    fputs("SCROLLBAR-TRACK-COLOR:#cccccc;\n", cssfile);
    fputs("}\n", cssfile);
    fputs("/* Menue */\n", cssfile);
    fputs("#menu a\n", cssfile);
    fputs("{\n", cssfile);
    fputs("display:block;\n", cssfile);
    fputs("background-color:#ffffff;\n", cssfile);
    fputs("color:black;\n", cssfile);
    fputs("text-decoration:none;\n", cssfile);
    fputs("font-family:verdana,sans-serif;\n", cssfile);
    fputs("font-size:10pt;\n", cssfile);
    fputs("width:140px;\n", cssfile);
    fputs("border-bottom:solid 1px #ffffff;\n", cssfile);
    fputs("border-top:solid 1px #ffffff;\n", cssfile);
    fputs("}\n", cssfile);
    fputs("#menu a:visited\n", cssfile);
    fputs("{\n", cssfile);
    fputs("background-color:#ffffff;\n", cssfile);
    fputs("color:black;\n", cssfile);
    fputs("text-decoration:none;\n", cssfile);
    fputs("font-family:verdana,sans-serif;\n", cssfile);
    fputs("font-size:10pt;\n", cssfile);
    fputs("width:140px;\n", cssfile);
    fputs("border-bottom:solid 1px #ffffff;\n", cssfile);
    fputs("border-top:solid 1px #ffffff;\n", cssfile);
    fputs("}\n", cssfile);
    fputs("#menu a:active\n", cssfile);
    fputs("{\n", cssfile);
    fputs("background-color:#ffffff;\n", cssfile);
    fputs("color:black;\n", cssfile);
    fputs("text-decoration:none;\n", cssfile);
    fputs("font-family:verdana,sans-serif;\n", cssfile);
    fputs("font-size:10pt;\n", cssfile);
    fputs("width:140px;\n", cssfile);
    fputs("border-bottom:solid 1px #ffffff;\n", cssfile);
    fputs("border-top:solid 1px #ffffff;6;\n", cssfile);
    fputs("}\n", cssfile);
    fputs("#menu a:hover\n", cssfile);
    fputs("{\n", cssfile);
    fputs("background-color:#e6e6e6;\n", cssfile);
    fputs("color:black;\n", cssfile);
    fputs("text-decoration:none;\n", cssfile);
    fputs("font-family:verdana,sans-serif;\n", cssfile);
    fputs("font-size:10pt;\n", cssfile);
    fputs("width:140px;\n", cssfile);
    fputs("border-bottom:solid 1px #000000;\n", cssfile);
    fputs("border-top:solid 1px #000000;\n", cssfile);
    fputs("}\n", cssfile);
    fputs("/* Menuetitel */\n", cssfile);
    fputs(".rubrik\n", cssfile);
    fputs("{\n", cssfile);
    fputs("background-color:#9198ab;\n", cssfile);
    fputs("color:white;\n", cssfile);
    fputs("text-decoration:none;\n", cssfile);
    fputs("font-family:verdana,sans-serif;\n", cssfile);
    fputs("font-size:10pt;\n", cssfile);
    fputs("width:140px;\n", cssfile);
    fputs("border-bottom:solid 1px #000000;\n", cssfile);
    fputs("border-top:solid 1px #000000;\n", cssfile);
    fputs("height:19px;\n", cssfile);
    fputs("}\n", cssfile);
    fputs("/* Textfeld */\n", cssfile);
    fputs(".textfeld\n", cssfile);
    fputs("{\n", cssfile);
    fputs("white-space:pre-wrap;\n", cssfile);
    fputs("}\n", cssfile);
    fputs("/* Fuss- und Kopfleiste */\n", cssfile);
    fputs(".leiste\n", cssfile);
    fputs("{\n", cssfile);
    fputs("background-color:#9198ab;\n", cssfile);
    fputs("color:white;\n", cssfile);
    fputs("text-decoration:none;\n", cssfile);
    fputs("font-family:verdana,sans-serif;\n", cssfile);
    fputs("font-size:10pt;\n", cssfile);
    fputs("height:17px;\n", cssfile);
    fputs("}\n", cssfile);
    fputs("/* Schriftform und -farbe von allgemeinen Links */\n", cssfile);
    fputs("a:link\n", cssfile);
    fputs("{\n", cssfile);
    fputs("color:blue;\n", cssfile);
    fputs("text-decoration:underline;\n", cssfile);
    fputs("font-family:courier;\n", cssfile);
    fputs("font-size:10pt;\n", cssfile);
    fputs("}\n", cssfile);
    fputs("a:visited\n", cssfile);
    fputs("{\n", cssfile);
    fputs("color:blue;\n", cssfile);
    fputs("text-decoration:underline;\n", cssfile);
    fputs("font-family:courier;\n", cssfile);
    fputs("font-size:10pt;\n", cssfile);
    fputs("}\n", cssfile);
    fputs("a:active\n", cssfile);
    fputs("{\n", cssfile);
    fputs("color:blue;\n", cssfile);
    fputs("text-decoration:underline;\n", cssfile);
    fputs("font-family:courier;\n", cssfile);
    fputs("font-size:10pt;\n", cssfile);
    fputs("}\n", cssfile);
    fputs("a:hover\n", cssfile);
    fputs("{\n", cssfile);
    fputs("color:#808080;\n", cssfile);
    fputs("background-color:white;\n", cssfile);
    fputs("text-decoration:none;\n", cssfile);
    fputs("font-family:courier;\n", cssfile);
    fputs("font-size:10pt;\n", cssfile);
    fputs("}\n", cssfile);
    fputs("form\n", cssfile);
    fputs("{\n", cssfile);
    fputs("margin-bottom:0px;\n", cssfile);
    fputs("}\n", cssfile);
    trace(report, "generate_css", "default http/style.css created");
   }
   s_fclose(cssfile);
}

/*---------------------------------------------------------------------------*/

int isamprnet (char *ip)
//*************************************************************************
//
// Stellt fest, ob es sich um eine Ampr-Net Adresse handelt.
//
//*************************************************************************
{
 if (m.httpttypw)
   return 0;
 else
 {
   if (! strncmp(ip, "44.", 3)) return 2;
   else if (! strncmp(ip, "127.", 4)) return 1;
   else return 0;
 }
}

/*---------------------------------------------------------------------------*/

void httpd::base64bin (char *in, char *out, int maxlen)
//*************************************************************************
//
// highly simplified base64-decoder, according RFC1521
// constraints: - no line feeds
//              - no inappropriate characters (lead to abort of conversion)
//              - no zero bytes within data
//
//*************************************************************************
{
  int i, a, end = 0;
  long outword = 0;

  while (*in && ! end && maxlen > 3)
  {
    for (i = 0; i < 4; i++)
    {
      if (! in[i]) end = 1;
      outword <<= 6;
      a = in[i];
      if (isalpha(a) && isupper(a)) a -= ('A');
      else if (isalpha(a) && islower(a)) a -= ('a' - 26);
      else if (isdigit(a)) a += 4;
      else if (a == '+') a = 62;
      else if (a == '/') a = 63;
      else a = 0; // text only! Padding with 0-Bytes
      outword |= a;
    }
    out[0] = (outword >> 16) & 255; // slow, but portable (byte order!)
    out[1] = (outword >> 8) & 255;
    out[2] = (outword) & 255;
    in += 4;
    out += 3;
    maxlen -= 3;
  }
  *out = 0;
}

/*---------------------------------------------------------------------------*/

void httpd::get_contentlength (char *buf)
//*************************************************************************
//
//*************************************************************************
{
  char *dop;

  dop = strchr(buf, ':');
  if (dop) contentlength = atol(dop + 1);
}

/*---------------------------------------------------------------------------*/

void httpd::get_field (char *buf, char *dest, unsigned maxlen)
//*************************************************************************
//
//*************************************************************************
{
  char *dop;

  dop = strchr(buf, ':');
  if (dop)
  {
    dop++;
    while (*dop == ' ') dop++;
    if (strlen(dop) >= maxlen) dop[maxlen - 1] = 0;
    strcpy(dest, dop);
  }
  else *dest = 0;
}

/*---------------------------------------------------------------------------*/

//void httpd::form_referer(void)
//*************************************************************************
//
//*************************************************************************
/*
{
  char tmp[80];
  char *hostpos = stristr(referer, host);

  if (referer[0] && host[0] && hostpos)
  {
    if ((strlen(hostpos + strlen(host)) > 79))
    {
      trace(serious, "httpd", "referer str too long, ip[%s]", b->peerip);
      strcpy(referer, "/");
      return;
    }
    strcpy(tmp, hostpos + strlen(host));
    strcpy(referer, tmp);
  }
  else strcpy(referer, "/");
}*/

/*---------------------------------------------------------------------------*/

void httpd::get_authorization (char *buf, int cookie)
//*************************************************************************
//
//*************************************************************************
{
  char *search;
  char *basic;

  char loginpw[50];
  char *locpw;

  if (cookie) search = m.boxname;
  else search = "Basic";
  basic = strstr(buf, search);

  if (basic)
  {
    basic += strlen(search);
    if (*basic) basic++;
    safe_strcpy(userpass, basic);

    base64bin(basic, loginpw, 49);

    locpw = strchr(loginpw, ':');
    if (locpw && locpw[0] && locpw[1])
    {
      if (cookie)
        safe_strcpy(cookie_pw, locpw + 1)
      else
        safe_strcpy(pw, locpw + 1)
      *locpw = ' ';
    }
    locpw = strchr(loginpw, ' ');
    if (locpw) *locpw = 0;

    loginpw[NAMELEN] = 0;
    if (cookie)
      strcpy(cookie_login, loginpw);
    else
      strcpy(login, loginpw);
  }
}

/*---------------------------------------------------------------------------*/

void httpd::get_request (void)
//*************************************************************************
//
//*************************************************************************
{
  char locinbuf[301];

  char *vers;

  getline(locinbuf, sizeof(locinbuf) - 1, 1);
  if ((m.tcpiptrace == 1) || (m.tcpiptrace == 8)) httplog("RX", locinbuf);
  char *locmethod = locinbuf;
  char *locuri = skip(locmethod);
  char *locprotocol = skip(locuri);
  char userpw[NAMELEN+5];

  skip(locprotocol);
  contentlength = 0L;
  content = NULL;
  userpass[0] = 0;
  status = 200;
  logout = 0;
  userlogin = 0;
  guestlogin = 0;
  pcbrowser = 0;
  appclient = 0;
  *sysopanswer = 0;
  guestview = 0;
  setview = -1;
  *file = 0;
  *login = 0;
  *pw = 0;
  *cookie_login = 0;
  *cookie_pw = 0;
  nocookie = 0;
  logoutmark = 0;
  formlogin = 0;
  publicfile = 0;
//  referer[0]=0;
  mimetype = NONE;
  *uri = 0;
  *host = 0;

  if (m.disable)
  {
    status = 503;
    return;
  }
  if (! locmethod || ! locuri || ! locprotocol || strlen(locmethod) > 10
      || strlen(locuri) > (sizeof(uri) - 2) || strlen(locprotocol) > 10)
  {
  //don't waste time with that ..
    status = 400;
    return;
  }

  //determine protocol version
  vers = stristr(locprotocol, "HTTP/");
  if (vers != locprotocol)
  {
    status = 400;
    return;
  }
  //check URL
  if (*locuri != '/')
  {
    status = 400;
    return;
  }

  safe_strcpy(uri, locuri);
  if      (! stricmp(locmethod, "GET"))  method = GET;
  else if (! stricmp(locmethod, "HEAD")) method = HEAD;
  else if (! stricmp(locmethod, "POST")) method = POST;
  else
  {
    status = 501;
    return;
  }
  // check if we should send a file
  if (strchr(uri, '.') && ! strchr(uri, '?'))
  { // hm, yes it is a dirty hack...
    snprintf(file, sizeof(file), "http%s", locuri);
    if (strstr(file, "..")) //no "../../etc/passwd" constructions
    {
      status = 403;
      return;
    }
    if (file[strlen(file) - 1] == '/') file[strlen(file) - 1] = 0;
#ifndef _WIN32
    if (access(file, R_OK))
    {
      status = 404;
      return;
    }
#endif
  }
  if (! stricmp(uri, "/logout"))
  { // Kopfzeilen erst noch lesen (Cookie), sonst setzt der Browser
    // die Verbindung zurueck, weil ungelesene Daten anstehen
    logout = 1;
  }
  if (! stricmp(uri, "/userlogin"))
  {
    if (m.httpguestfirst)
    {
      userlogin = 1;
      safe_strcpy(login, "");
      safe_strcpy(pw, "");
      safe_strcpy(cookie_login, "");
      safe_strcpy(cookie_pw, "");
    }
  }
#ifdef _GUEST
  if (! stricmp(uri, "/guestlogin"))
  {
    guestlogin = 0;
    safe_strcpy(login, "");
    safe_strcpy(pw, "");
    safe_strcpy(cookie_login, "");
    safe_strcpy(cookie_pw, "");
  }
#endif

  if (httpsurface == 0)
  {
  //check for valid url - this is really needed only if not using frames
  //when header is generated before cmd parsing
    if (strcmp(uri, "/") && strncmp(uri, "/cmd?", 5)
        && strncmp(uri, "/bread/", 7) && strncmp(uri, "/send?", 6)
        && strcmp(uri, "/send") && strcmp(uri, "/ask")
        && strcmp(uri, "/sendok") && strcmp(uri, "/askok")
        && strcmp(uri, "/userlogin") && strcmp(uri, "/mlogin")
        && strcmp(uri, "/logout") && strncmp(uri, "/design?", 8)
        && strcmp(uri, "/login") && strcmp(uri, "/command")
#ifdef _GUEST
        && strcmp(uri, "/guestlogin")
#endif
        && ! (strchr(uri, '.') && ! strchr(uri, '?'))
     )
    {
      status = 404;
      return;
    }
  }
  else
  {
    if (strcmp(uri, "/") && strncmp(uri, "/cmd?", 5)
        && strncmp(uri, "/bread/", 7) && strncmp(uri, "/send?", 6)
        && strcmp(uri, "/send") && strcmp(uri, "/ask")
        && strcmp(uri, "/sendok") && strcmp(uri, "/askok")
        && strcmp(uri, "/userlogin") && strcmp(uri, "/mlogin")
        && strcmp(uri, "/logout") && strncmp(uri, "/design?", 8)
#ifdef _GUEST
        && strcmp(uri, "/guestlogin")
#endif
        && ! (strchr(uri, '.') && ! strchr(uri, '?'))
     )
    {
     status = 404;
     return;
    }
  }
  do //request is ok .. now parse the headers
  {
    getline(locinbuf, sizeof(locinbuf) - 1, 1);
    if ((m.tcpiptrace == 1) || (m.tcpiptrace == 8))
      httplog("RX", locinbuf);
    if (*locinbuf)
    {
      if (stristr(locinbuf, "Authorization") == locinbuf)
      {
        get_authorization(locinbuf, 0);

      }
      if (stristr(locinbuf, "Cookie") == locinbuf)
      {
        char mark[CALLEN+10];
        char *gv = strstr(locinbuf, "bcmview=");
        if (gv && gv[8] >= '1' && gv[8] <= '6') guestview = gv[8] - '0';
        snprintf(mark, sizeof(mark), "%s=-", m.boxname);
        if (strstr(locinbuf, mark))
          logoutmark = 1;
        else
          get_authorization(locinbuf, 1);
      }

/*      if (stristr(locinbuf, "Referer") == locinbuf)
        get_field(locinbuf, referer, sizeof(referer)); */
      if (stristr(locinbuf, "X-BCM-Client:") == locinbuf) appclient = 1;
      if (stristr(locinbuf, "X-BCM-Sysop:") == locinbuf)
      {
        char *a = locinbuf + 12;
        while (*a == ' ') a++;
        safe_strcpy(sysopanswer, a);
        rm_crlf(sysopanswer);
      }
      if (stristr(locinbuf, "User-Agent") == locinbuf)
      { // Windows-/Linux-PC? (Mac, iPad und Smartphones zaehlen nicht dazu)
        pcbrowser = (stristr(locinbuf, "Windows")
                     || stristr(locinbuf, "X11")
                     || stristr(locinbuf, "Linux")
                     || stristr(locinbuf, "CrOS"))
                    && ! stristr(locinbuf, "Android")
                    && ! stristr(locinbuf, "Mobile");
      }
      if (stristr(locinbuf, "Host") == locinbuf)
        get_field(locinbuf, host, sizeof(host));

      if (stristr(locinbuf, "Content-length") == locinbuf)
        get_contentlength(locinbuf);

    }
  }
  while (*locinbuf);
  if (logout)
  {
    status = 401;
    return;
  }
#ifdef _GUEST
  // "Anmelden" als Gast: ein vorhandenes Gast-Cookie darf nicht wieder
  // als Anmeldung gelten, sonst erscheint das Anmeldeformular nie
  if (userlogin && ! stricmp(cookie_login, m.guestcall))
  {
    *cookie_login = *cookie_pw = 0;
    if (! stricmp(login, m.guestcall)) *login = *pw = 0;
  }
#endif
  // Impressum, Datenschutz, Stylesheet und Symbole sind ohne Anmeldung
  // abrufbar (muessen auch auf der Anmeldeseite erreichbar sein)
  if (*file && (! strcmp(file, "http/imprint.html")
                || ! strcmp(file, "http/privacy.html")
                || ! strcmp(file, "http/modern.css")
                || ! strcmp(file, "http/aurora.css")
                || ! strcmp(file, "http/klar.css")
                || ! strcmp(file, "http/favicon.png")
                || ! strcmp(file, "http/logo.gif")))
  {
    publicfile = 1;
    return;
  }
  if (modern_formlogin())
  {
    if (! stricmp(uri, "/mlogin") && method == POST
        && contentlength > 0 && contentlength < 1000)
    { // Anmeldung ueber das Formular der modernen Oberflaeche
      read_content();
      formlogin = 1;
      *cookie_login = *cookie_pw = 0;
      get_postarea("lcall=", login, CALLEN);
      get_postarea("lpw=", pw, NAMELEN);
      cut_blanktab(login);
      strupr(login);
#ifdef _GUEST
      { // Gastzugang ohne sichtbares Passwort
        char lguest[4];
        get_postarea("lguest=", lguest, 2);
        if (*lguest == '1' && strcmp(m.guestcall, "OFF"))
        {
          safe_strcpy(login, m.guestcall);
          get_ttypw(m.guestcall, guestpw);
          safe_strcpy(pw, guestpw);
        }
      }
#endif
      if (! *login || ! *pw)
      {
        status = 401;
        return;
      }
    }
    else if (logoutmark)
    { // nach dem Abmelden eine im Browser gespeicherte
      // Basic-Anmeldung nicht mehr akzeptieren
      *login = *pw = 0;
    }
  }

#ifdef _GUEST
  if (m.httpguestfirst || guestlogin)
  {
  //dh8ymb: falls author. fail und "not userlogin" und _guest
  //        dann login als guest
  if (! userlogin)
    if (((! *login && ! *cookie_login) || (! *pw && ! *cookie_pw)) )
    {
      safe_strcpy(login, m.guestcall);
      get_ttypw(m.guestcall, guestpw);
      safe_strcpy(pw, guestpw);
    }
  }
#endif
  if (((! *login && ! *cookie_login) || (! *pw && ! *cookie_pw))
#ifdef FILES_WITHOUT_PW
     && ! *file
#endif
     )
  { //shortcut ..
    status = 401;
    return;
  }
#ifdef FILES_WITHOUT_PW
  if (! *file)
  {
#endif
    // oe3dzw ttypw nur beim Drahtzugang, sonst Name des Users
    if (*login)
    {
      if (isamprnet(b->peerip) > 0)
        get_httppw(login, userpw);
      else
        get_ttypw(login, userpw);
      if (! *pw || stricmp(userpw, pw))
      {
        status = 401;
        pwlog(b->peerip, b->uplink, "bad password");
        return;
      }
      else b->pwok = OK;
    }
    else
    {
      if (isamprnet(b->peerip) > 0)
        get_httppw(cookie_login, userpw);
      else
        get_ttypw(cookie_login, userpw);
      if (! *cookie_pw || stricmp(userpw, cookie_pw))
      {
        status = 401;
        pwlog(b->peerip, b->uplink, "bad cookie");
        return;
      }
      else
        b->pwok = OK;
      safe_strcpy(pw, cookie_pw);
      safe_strcpy(login, cookie_login);
      nocookie = 1;
    }
    strupr(login);
    loaduser(login, u, 0);
    pick_surface();
    sprintf(t->name, "/%s", login);
#ifdef FILES_WITHOUT_PW
  }
#endif
  b->charset = 1;
  //get_ttycharset(login) ..
  if (contentlength && ! content)
  {
    read_content();
  }
  else if (method == POST && ! content)
  {
    status = 400;
    return;
  }
  locuri = strchr(uri, '?');
  if (locuri)
  {
    if (! content)
    {
      *locuri = 0;
      content = locuri + 1;
    }
  }
//  form_referer();
  if (! stricmp(uri, "/design"))
  { // Design wechseln: am Benutzer speichern (getrennt fuer PC und
    // Mobilgeraet/Mac, falls der Sysop httppcsurface nutzt), sofort wirksam
    char sv[4];
    int n;
    *sv = 0;
    get_postarea("s=", sv, 2);
    n = atoi(sv);
    if (isdigit((unsigned char) *sv) && n >= 0 && n <= 6
        && is_guest() && m.httpcookie)
    { // Gaeste teilen sich ein Konto: Wahl nur fuer diese Sitzung,
      // als Sitzungs-Cookie (verschwindet beim Schliessen des Browsers)
      guestview = n;
      setview = n;
      pick_surface();
    }
    else
    if (isdigit((unsigned char) *sv) && n >= 0 && n <= 6
        && ! is_guest() && ! stricmp(u->call, login))
    {
      if (pcbrowser && m.httppcsurface) u->httpsurfacepc = n;
      else u->httpsurface = n;
      saveuser(u);
      pick_surface();
    }
    strcpy(uri, "/");
    content = NULL;
  }
  else
  { // Ansicht nur fuer diese eine Anfrage, z.B. /cmd?cmd=d+n&bcmview=3
    // (fuer Programme, die die Textausgabe auswerten), ebenso mit der
    // Kopfzeile "X-BCM-Client: <name>". Nichts wird gespeichert, kein Cookie.
    char sv[4];
    *sv = 0;
    get_postarea("bcmview=", sv, 2);
    if (*sv >= '1' && *sv <= '6' && ! sv[1]) httpsurface = *sv - '1';
    else if (appclient) httpsurface = 2; // wie bcmview=3: reine Textansicht
  }
}

/*---------------------------------------------------------------------------*/

void httpd::pick_surface (void)
//*************************************************************************
//
// Waehlt die Ansicht: eigene Wahl des Benutzers (am PC bzw. am
// Mobilgeraet/Mac), sonst die Vorgabe des Sysops
//
//*************************************************************************
{
  int pc = (pcbrowser && m.httppcsurface);
  int own = pc ? u->httpsurfacepc : u->httpsurface;

  if (is_guest()) own = m.httpcookie ? guestview : 0;
  if (own >= 1 && own <= 6)
    httpsurface = own - 1;
  else if (pc)
    httpsurface = m.httppcsurface - 1;
  else
    httpsurface = m.defhttpsurface;
}

/*---------------------------------------------------------------------------*/

void httpd::put_design_links (const char *target, int rows)
//*************************************************************************
//
// Auswahl der Ansicht (steht in jeder Ansicht). Gaeste teilen sich ein
// Konto; ihre Wahl gilt per Sitzungs-Cookie nur bis zum Schliessen des
// Browsers (nur wenn httpcookie 1).
//
//*************************************************************************
{
  static const struct { int n; const char *de, *en; } tab[] =
  {
    { 6, "Klar", "Klar" }, { 5, "Aurora", "Aurora" },
    { 4, "Schlicht", "Simple" }, { 2, "Klassisch", "Classic" },
    { 0, NULL, NULL }
  };
  int i;
  int de = (stristr(u->sprache, "DL") || stristr(u->sprache, "BAY")
            || stristr(u->sprache, "BW"));

  if (is_guest() && ! m.httpcookie) return;
  if (rows)
  { // als Block im Menue der klassischen Ansicht
    html_putf("<table width=\"140\" border=\"0\" cellpadding=\"0\" cellspacing=\"0\" id=\"menu\" align=\"center\">");
    html_putf("<tr><td class=\"rubrik\"><b>&nbsp;%s</b></td></tr>",
              de ? "Ansicht" : "View");
    for (i = 0; tab[i].n; i++)
    {
      if (httpsurface == tab[i].n - 1)
        html_putf("<tr><td><b>&nbsp;%s &#10003;</b></td></tr>",
                  de ? tab[i].de : tab[i].en);
      else
        html_putf("<tr><td><a href=\"/design?s=%d\">&nbsp;%s</a></td></tr>",
                  tab[i].n, de ? tab[i].de : tab[i].en);
    }
    html_putf("</table>");
    return;
  }
  html_putf("<span class=\"design\">%s ", de ? "Ansicht:" : "View:");
  for (i = 0; tab[i].n; i++)
  {
    if (i) html_putf(" | ");
    if (httpsurface == tab[i].n - 1)
      html_putf("<b>%s</b>", de ? tab[i].de : tab[i].en);
    else
      html_putf("<a href=\"/design?s=%d\"%s>%s</a>", tab[i].n, target,
                de ? tab[i].de : tab[i].en);
  }
  html_putf("</span>\n");
}

/*---------------------------------------------------------------------------*/

void httpd::read_content (void)
//*************************************************************************
//
//*************************************************************************
{
  if (contentlength)
  {
    long l;
/* dh8ymb: wozu?
    if (contentlength > MAXMAILLEN)
    {
      trace(serious, "httpd", "content too long, ip [%s]", b->peerip);
      status = 500;
      return;
    }
*/
    content = (char *) t_malloc(contentlength + 1, "hcon");
    *content = getv(); //skip leading CR/LFs
              //(some?) browsers put two newlines before content
    while (*content == LF || *content == CR) *content = getv();
    for (l = 1; l < contentlength; l++) content[l] = getv();
    content[l] = 0;
  }
}

/*---------------------------------------------------------------------------*/

void httpd::get_postarea (char *tag, char *result, int max, unsigned wrap)
//*************************************************************************
//
//*************************************************************************
{
  unsigned int i;
  *result = 0;
  char *firstresult = result;
  char *found;
  char hex[3];
  unsigned val;

  if (! content) return;
  found = stristr(content, tag);
  if (found)
  {
    found += strlen(tag);
    while (*found && *found != '&' && max)
    {
      if (*found == '+') *result = ' ';
      else if (*found == '%' && found[1] && found[2])
      {
        hex[0] = found[1];
        hex[1] = found[2];
        hex[2] = 0;
        sscanf(hex, "%2X", &val);
        found += 2;
        if (val == 0x0D)
        {
          found++;
          continue;
        }
        *result = val;
      }
      else *result = *found;
      result++;
      found++;
      max--;
      *result = 0;
    }
  }
  // do word wrapping since the browser seems not to be able to do it
  if (wrap)
  {
    result = firstresult;
    while (*result)
    {
      if (*result == LF)
      {
        result++;
        continue;
      }
      for (i = 0; i < wrap && result[i] && result[i] != LF; i++);
      if (i == wrap)
      {
        while (i && result[i] != ' ') i--;
        if (! i) i = wrap;
        else result[i] = LF;
      }
      result += i;
    }
  }
}

/*---------------------------------------------------------------------------*/

void httpd::put_header (char *title)
//*************************************************************************
//
// creates HTTP header, puts <HTML>...<BODY> if title!=NULL
//
//*************************************************************************
{

  struct
  { int status;
    char *phrase;
  }
  st_tab[] =
  {
    { 200, "OK" },
    { 201, "Created" },
    { 202, "Accepted" },
    { 204, "No Content" },
    { 301, "Moved Permanently" },
    { 302, "Moved Temporarily" },
    { 304, "Not Modified" },
    { 400, "Bad Request" },
    { 401, "Unauthorized" },
    { 403, "Forbidden" },
    { 404, "Not Found" },
    { 500, "Internal Server Error" },
    { 501, "Not Implemented" },
    { 502, "Bad Gateway" },
    { 503, "Service Unavailable" },
    { 0, "Unknown" }
  };
  int st;
  int expsec;
  char *mimestr;
  int ht = b->http;

  FILE *wavfile = NULL;
  FILE *backfile = NULL;
  b->http = 1;

  for (st = 0; st_tab[st].status; st++)
  {
    if (st_tab[st].status == status) break;
  }
  html_putf("HTTP/1.0 %d %s\n", status, st_tab[st].phrase);
  html_putf("Date: %s\n", ht_time(ad_time()));
  html_putf("Server: " STD_BOXHEADER "/" VNUMMER "\n");
  if (setview > 0)
    html_putf("Set-Cookie: bcmview=%d; path=/; HttpOnly; SameSite=Lax\n",
              setview);
  else if (setview == 0)
    html_putf("Set-Cookie: bcmview=; path=/; expires=%s;\n",
              ht_time(ad_time() - 86400));
  if (status == 401 && modern_formlogin())
  { // eigene Anmeldeseite statt Passwortfenster des Browsers;
    // nach dem Abmelden merkt sich ein Sitzungs-Cookie den Zustand
    if (logout || logoutmark)
      html_putf("Set-Cookie: %s=-; path=/; HttpOnly; SameSite=Lax\n",
                m.boxname);
  }
  else if (status == 401)
  {
    if (strcmp(uri, "/logout"))
      html_putf("WWW-Authenticate: Basic realm=\"%s\"\n", m.boxname);
    html_putf("Set-Cookie: %s=; path=/; expires=%s;\n",
               m.boxname, ht_time(ad_time()) );
//   html_putf("Set-Cookie: %s=; path=/; expires=Tue, 01 Jan 1980 1:00 GMT;",
//              m.boxname);
//   html_putf("Cache-Control: max-age=0 Cache-Control: must-revalidate\n");
  }
  else if (status == 200 && ! strcmp(uri, "/") && *pw && ! nocookie
           && m.httpcookie)
       {
         html_putf("Set-Cookie: %s=%s; path=/; expires=%s; HttpOnly; SameSite=Lax\n",
                   m.boxname, userpass, ht_time(ad_time() + MAXAGE));
//         html_putf("Set-Cookie: %s=%s; path=/; expires=%s;",
//                     m.boxname, userpass, ht_time(ad_time() + MAXAGE));
//         html_putf("Cache-Control: max-age=0\nCache-Control: must-revalidate\n");
       }
  if (mimetype == NONE && status == 200)
  {
    if (stristr(uri, ".jpg")) mimetype = JPG;
    if (stristr(uri, ".gif")) mimetype = GIF;
    if (stristr(uri, ".wav")) mimetype = WAV;
    if (stristr(uri, ".css")) mimetype = CSS;
    if (stristr(uri, ".png")) mimetype = PNG;
    if (stristr(uri, ".ico")) mimetype = ICO;
    if (stristr(uri, ".svg")) mimetype = SVG;
  }
  switch (mimetype)
  {
    case JPG: mimestr = MIME_JPG; break;
    case GIF: mimestr = MIME_GIF; break;
    case BIN: mimestr = MIME_BIN; break;
    case WAV: mimestr = MIME_WAV; break;
    // correct types are required by current browsers (standards mode)
    case CSS: mimestr = "text/css"; break;
    case PNG: mimestr = "image/png"; break;
    case ICO: mimestr = "image/x-icon"; break;
    case SVG: mimestr = "image/svg+xml"; break;
    default:  mimestr = MIME_TXT;
  }
  html_putf("Content-type: %s\n", mimestr);
    html_putf("Cache-Control: max-age=0\nCache-Control: must-revalidate\n");
  if (status == 200)
  {
    if (*file)
    {
      html_putf("Content-length: %ld\n", filesize(file));
      html_putf("Last-modified: %s\n", ht_time(file_isreg(file)));
    }
    else
    {
      expsec = 1800;
      if (stristr(uri, "/send") == uri) expsec = 8000; //OE3DZW was 7200
      html_putf("Expires: %s\n", ht_time(ad_time() + expsec));
    }
  }
  html_putf("\n");
  if (status != 200) //something is wrong ..
  {
    if (status != 401 && status != 404 && status != 503)
      trace(replog, "httpd", "strange request from [%s]", b->peerip);
    if (IS_MODERN(httpsurface) || IS_MODERN(m.defhttpsurface))
    {
      put_modern_error(st_tab[st].phrase);
      return;
    }
    if (! strcmp(uri, "/logout"))
    {
      html_putf("<html><head><title>%s</title></head>\n", m.boxname);
      html_putf("<body><h1>%s</h1>\n", m.boxname);
    }
    else
    {
      html_putf("<html><head><title>%s</title></head>\n", st_tab[st].phrase);
      html_putf("<body><h1>%s (%d)</h1>\n", st_tab[st].phrase, status);
    }
    if (status == 503) // m.disable=1
    {
      html_putf(ms(m_maintenance), m.boxname);
      return;
    }
    if (! logout)
    {
      html_putf("<p>An error ocurred while processing your query.</p>\n");
#ifdef _GUEST
     if (strcmp(m.guestcall, "OFF"))
     {
       get_ttypw(m.guestcall, guestpw);
       if (strlen(guestpw) > 1)
       {
         // Gast-Passwort wird nicht mehr angezeigt
         html_putf("<p><b>Read-only guest access is available.</b><br>\n");
         html_putf("<b>If you need full access contact sysop %s!</b></p>\n",
                    m.sysopcall);
       }
       else
       if (m.httpguestfirst)
         html_putf("HTTPD guest error: no ttypw set for guestcall - inform sysop!</p>\n");
     }
#endif
    }
    else
    {
      // leider behalten die Browser die Authentization-Info bis zum Browserneustart,
      // so dass der Browser ein neues Cookie anfordert wenn er nicht neugestartet wird!
      html_putf("<p> Your cookie has been removed... now close all browser windows to take effect!</p>\n");
    }
    html_putf("<b>" STD_BOXHEADER "</b> - Version " VNUMMER " - <i>httpd</i>\n");
    html_putf("</body></html>\n");
  }
  if (title && IS_MODERN(httpsurface))
  {
    put_modern_head(title);
    b->http = ht;
    return;
  }
  if (title)
  {
    html_putf("<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01 Transitional//EN\">");
    html_putf("<html><head>\n");
    if (m.httprobots)
    {
      html_putf("<meta name=\"ROBOTS\" content=\"INDEX,FOLLOW\">\n");
      html_putf("<meta name=\"DESCRIPTION\" content=\"PACKET RADIO MAILBOX %s\">\n",
                m.boxname);
    }
    else
      html_putf("<meta name=\"ROBOTS\" content=\"NOINDEX,NOFOLLOW\">\n");
    html_putf("<meta http-equiv=\"expires\" content=\"0\">\n");
    html_putf("<meta http-equiv=\"Content-Type\" content=\"text/html; charset=iso-8859-1\">\n");
    html_putf("<title>%s - %s</title>", m.boxname, title);
    if (httpsurface == 1)
    {
      html_putf("<link rel=\"stylesheet\" type=\"text/css\" href=\"style.css\">");
      html_putf("<script type=\"text/javascript\">\n"
                "<!--\n"
                "function BlurLinks()\n"
                "{\n"
                " lnks=document.getElementsByTagName('a');\n"
                " for(i=0;i<lnks.length;i++)\n"
                " {\n"
                "   lnks[i].onfocus=new Function(\"if(this.blur)this.blur()\");\n"
                " }\n"
                "}\n"
                "onload=BlurLinks;\n"
                "-->\n"
                "</script>\n");
    }
    html_putf("</head>\n");
    if (httpsurface != 1)
    {
      backfile = s_fopen("http/back.jpg", "srt");
      if (backfile)
      {
        s_fclose(backfile);
        html_putf("<body BGCOLOR=" BGCOL " background=\"/back.jpg\">\n");
      }
      else
        html_putf("<body BGCOLOR=" BGCOL ">\n");
    }
    else
      html_putf("<body>\n");
    wavfile = s_fopen("http/qsl.wav", "srt");
    if (wavfile)
    {
      s_fclose(wavfile);
      html_putf("<EMBED src=\"qsl.wav\" autostart=true loop=false height=0 width=0 volume=100>\n");
    }
  }
  b->http = ht;
  return;
}

/*---------------------------------------------------------------------------*/

void httpd::put_sendform (char *to, char *lt, char *subj, char *read_)
//*************************************************************************
//
//*************************************************************************
{
  if (! to) to = "";
  if (! lt) lt = "";
  if (! subj) subj = "";
  if (IS_MODERN(httpsurface))
  {
    put_modern_sendform(to, lt, subj, read_);
    return;
  }
  html_putf("<h2><i>%s</i></h2>\n", ms(m_http_sendmail));
  html_putf("<pre><form method=post action=\"/sendok\">\n");
  if (! strcmp(to, m.sysopcall))
  {
    if (! m.httpshowsysopcall)
      html_putf("%20s: <input type=\"text\" name=\"to\" "
                "value=\"\" size=30><BR>", ms(m_http_to));
    else
      html_putf("%20s: %s <input type=\"hidden\" <name=\"to\" "
                "value=\"%s\" size=8><BR>", ms(m_http_to), to, to);
  }
  else
    html_putf("%20s: <input type=\"text\" name=\"to\" "
              "value=\"%s\" size=30><BR>", ms(m_http_to), to);
  html_putf("%20s: <input type=\"text\" name=\"life\" "
            "value=\"%s\" size=3><BR>", ms(m_http_lifetime), lt);
  html_putf("%20s: <input type=\"text\" name=\"subj\" "
            "value=\"%s\" size=70>\n", ms(m_http_subject), subj);
  html_putf("<br>");
  html_putf("<tt><textarea name=\"text\" rows=15"
            " cols=79 hscroll=\"no\" wrap=\"virtual\">\n");
  if (read_ && *read_)
    mbread(read_, 3);
  html_putf("</textarea></tt>\n");
  html_putf("<BR><input type=\"submit\" value=\"%s\">", ms(m_http_sendmail));
  html_putf("&nbsp;<input type=\"reset\" value=\"%s\">", ms(m_http_clearform));
//  html_putf("&nbsp;<input type=\"file\" name=\"attach\" value=\"\">");
  html_putf("\n</form></pre>\n");
}

/*---------------------------------------------------------------------------*/

void httpd::put_createlogin (char *createlogin, char *createpw) //dh8ymb
//*************************************************************************
//
//*************************************************************************
{
  if (! createlogin) createlogin = "";
  if (! createpw) createpw = "";
  if (IS_MODERN(httpsurface))
  {
    put_modern_createlogin(createlogin, createpw);
    return;
  }
  html_putf("<h2><i>Create a new account</i></h2>");
  html_putf("<pre><form method=post action=\"/askok\">\n");
  html_putf("To create your own account, type in your logincallsign\n");
  html_putf("and choose a password (max. 8 characters). Then click CREATE.\n");
  html_putf("Note: This works only if a TTYPW password is not set for your callsign yet!\n");
  html_putf("If you want to change your TTYPW or you forgot the password,\n");
  html_putf("write a mail to sysop (%s) by clicking \"send sysop\"<BR><P>\n",
             m.sysopcall);
  html_putf("   Login: <input type=\"text\" name=\"createlogin\" "
              "value=\"%s\" size=8><BR>", createlogin);
  html_putf("Password: <input type=\"text\" name=\"createpw\" "
              "value=\"%s\" size=8>\n", createpw);
  html_putf("<BR><BR><BR><BR><input type=\"submit\" value=\"Create\">");
  html_putf("&nbsp;<input type=\"reset\" value=\"Reset\">\n");
  html_putf("</form></pre>\n");
}

/*---------------------------------------------------------------------------*/

void httpd::put_homepage (char *cmd)
//*************************************************************************
//
//*************************************************************************
{
  FILE *logofile = NULL;
  FILE *menuefile = NULL;
  char menue_line[LINELEN+1];
  char filename[20];

  if (! cmd) cmd = "";
  static char tar[] = " target=\"txt\"";

  if (IS_MODERN(httpsurface))
  {
    put_modern_homepage();
    return;
  }

  strupr(login);
//  loaduser(login, u, 0);
  if (httpsurface == 0)
  {
    logofile = s_fopen("http/logo.gif", "srt");
    if (logofile)
    {
      s_fclose(logofile);
      html_putf("<IMG SRC=\"logo.gif\" BORDER=\"0\" ALT=\"Logo %s\" HEIGHT=\"25\"> ", m.boxname);
    }
    html_putf("<B><FONT SIZE=+2>%s - </FONT></B>", m.boxname);
    html_putf("<B><FONT SIZE=+2>" LOGINSIGN "</FONT></B>"
             "<FONT SIZE=0> [%s]</FONT>\n", m.boxheader);
    html_putf("<br><tt><b>Login: <FONT COLOR=\"#ff0000\">%s @ %s</FONT><FONT COLOR=\"#000000\"></FONT></b></tt>\n",
             u->call, u->mybbs);
  }
  if (httpsurface != 1)
  {
    html_putf("<form method=get action=\"/cmd\"%s>\n", tar);
    html_putf("Command: <input name=\"cmd\" value=\"%s\" size=40>", cmd);
    html_putf("  <input type=\"submit\" value=\"Execute\">\n");
    html_putf("</form>\n");
    if (httpsurface == 0)
      html_putf("<a href=\"/\" target=\"_parent\">home</a> |\n");
    else
      html_putf("<a href=\"/\">home</a> |\n");
    html_putf("<a href=\"/cmd?cmd=c+300\"%s>newest check</a> |\n", tar);
#ifdef _GUEST
    if (strcmp(m.guestcall, login)) //dh8ymb: Guests haben keine eigenen Mails
#endif
    {
      html_putf("<a href=\"/cmd?cmd=d+n\"%s>d n</a> |\n", tar);
      html_putf("<a href=\"/cmd?cmd=d+-20\"%s>newest own</a> |\n", tar);
    }
    html_putf("<a href=\"/cmd?cmd=d+b\"%s>boards</a> |\n", tar);
    html_putf("<a href=\"/cmd?cmd=h+index\"%s>help index</a> |\n",tar);
    html_putf("<a href=\"/cmd?cmd=log+-z\"%s>log</a> |\n", tar);
    html_putf("<a href=\"/cmd?cmd=ps+-ru\"%s>ps</a> |\n", tar);
#ifdef _GUEST //dh8ymb
    if (! strcmp(m.guestcall, login))
    {
      if (m.httpguestfirst)
      {
        html_putf("<a href=\"/userlogin\" target=_top>userlogin</a> |\n");
      }
      html_putf("<a href=\"/send\"%s>send sysop</a> |\n", tar);
      if (m.httpaccount && (isamprnet(b->peerip) == 0))
                         // 44.x und 127.x IP's nutzen den Namen als PW
        html_putf("<a href=\"/ask\"%s>create account</a> |\n", tar);
    }
    else
#endif
      html_putf("<a href=\"/send\"%s>send</a> |\n", tar);
    html_putf("<a href=\"/cmd?cmd=sl\"%s>slog</a> |\n", tar);
    html_putf("<a href=\"/cmd?cmd=st+f\"%s>status forward</a> |\n", tar);
    html_putf("<a href=\"/cmd?cmd=l+baybox+-30\"%s>bcm news</a> |\n", tar);
    html_putf("<a href=\"/cmd?cmd=u\"%s>users</a> |\n", tar);
    html_putf("<a href=\"/cmd?cmd=v\"%s>version</a> |\n", tar);
#ifdef _GUEST //dh8ymb
    if (! strcmp(m.guestcall, login))
    {
      html_putf("<a href=\"/logout\" target=_parent>remove cookie</a><br>\n");
    }
    else
#endif
    {
      html_putf("<a href=\"/logout\" target=_parent>remove cookie</a> |\n");
      html_putf("<a href=\"/cmd?cmd=ct\"%s>checktime</a> |\n", tar);
      html_putf("<br>\n");
      put_design_links(" target=_parent");
      html_putf("<br>\n");
    }
/*
#ifdef _WIN32
#include "winsock.h"
  char hostname[65];
  hostent *h = NULL;
  if (myhostname(hostname, 64) != -1)
  {
    hostname[65] = 0;
    h = gethostbyname(hostname);
    if (h != NULL)
    {
      html_putf("<BR><a href=ftp://%s@%s:%d>FTP (Filesurf)</a> |\n",
                 login, inet_ntoa(*(reinterpret_cast<in_addr*>(h->h_addr))), m.ftp_port);
      html_putf("<a href=nntp://%s:%d>NNTP-Access</a>\n",
                 inet_ntoa(*(reinterpret_cast<in_addr*>(h->h_addr))), m.nntp_port);
    }
    else
      trace(report, "put_homepage", "Error resolving own hostname");
  }
#endif
*/
  }
  if (httpsurface == 2)
    html_putf("<hr>\n");
  if (httpsurface == 1)
  {
    html_putf("<A NAME=\"start\"></A>");
    html_putf("<table bgcolor=\"#000000\" cellspacing=\"0\" cellpadding=\"0\" border=\"0\" width=\"100%%\">");
    html_putf("<tr><td width=\"100%%\"><table cellspacing=\"1\" cellpadding=\"0\" border=\"0\" width=\"100%%\">");
    html_putf("<tr><td align=\"right\" width=\"100%%\" colspan=\"3\" bgcolor=\"#646B84\" class=\"leiste\">" LOGINSIGN "</td></tr>");
    html_putf("<tr><td bgcolor=\"#ffffff\" valign=\"top\" width=\"140\" rowspan=\"3\">");
    html_putf("<table border=\"0\" cellpadding=\"0\" cellspacing=\"0\" width=\"140\">");
    logofile = s_fopen("http/logo.gif", "srt");
    if (logofile)
    {
      s_fclose(logofile);
      html_putf("<br><CENTER><IMG SRC=\"logo.gif\" alt=\"\" BORDER=\"0\" HEIGHT=\"25\"></CENTER>");
    }
    else
      html_putf("<br>");
    html_putf("<tr><td><CENTER><FONT SIZE=0>Packet Radio Mailbox</FONT></CENTER></td></tr>");
    html_putf("<tr><td><CENTER><H1>%s</H1></CENTER></td></tr>", m.boxname);
    html_putf("<tr><td><CENTER><FONT SIZE=0>[%s]</FONT></CENTER><br></td></tr>", m.boxheader);
    html_putf("<tr><td><CENTER><b>&nbsp;Login: <FONT COLOR=\"#ff0000\">%s</FONT><FONT COLOR=\"#000000\"></FONT></b></CENTER>", u->call);
    html_putf("<br><br></td></tr><tr>");
    html_putf("<td valign=\"top\" align=\"center\" width=\"100%%\">");
    html_putf("<table width=\"140\" border=\"0\" cellpadding=\"0\" cellspacing=\"0\" id=\"menu\" align=\"center\">");
    html_putf("<tr><td class=\"rubrik\"><b>&nbsp;%s</b></td></tr>", ms(m_http_commands));
    html_putf("<tr><td><form method=get action=\"/cmd\"><input name=\"cmd\" value=\"\" size=20></form></td></tr>");
    html_putf("<tr><td><a href=\"/\">&nbsp;%s</a></td></tr>", ms(m_http_home));
    html_putf("</table></td></tr></table>");
    html_putf("<table width=\"140\" border=\"0\" cellpadding=\"0\" cellspacing=\"0\" id=\"menu\" align=\"center\">");
    html_putf("<tr><td class=\"rubrik\"><b>&nbsp;%s</b></td></tr>", ms(m_http_user));
#ifdef _GUEST //dh8ymb
    if (! strcmp(m.guestcall, login))
    {
      if (m.httpguestfirst)
      {
        html_putf("<tr><td><a href=\"userlogin\">&nbsp;%s</a></td></tr>", ms(m_http_login));
      }
      if (m.httpaccount && (isamprnet(b->peerip) == 0))
                           // 44.x und 127.x IP's nutzen den Namen als PW
        html_putf("<tr><td><a href=\"ask\">&nbsp;%s</a></td></tr>", ms(m_http_createaccount));
    }
#endif
    html_putf("<tr><td><a href=\"logout\">&nbsp;%s</a></td></tr>", ms(m_http_removecookie));
    html_putf("</table>");
    html_putf("<table width=\"140\" border=\"0\" cellpadding=\"0\" cellspacing=\"0\" id=\"menu\" align=\"center\">");
    html_putf("<tr><td class=\"rubrik\"><b>&nbsp;%s</b></td></tr>", ms(m_http_mail));
#ifdef _GUEST
    if (strcmp(m.guestcall, login)) // GUEST hat keine eigenen Mails
#endif
    {
      html_putf("<tr><td><a href=\"cmd?cmd=d+-20\">&nbsp;%s</a></td></tr>", ms(m_http_listusermail));
    }
#ifdef _GUEST
    if (! strcmp(m.guestcall, login)) // GUEST darf nur dem Sysop mailen
    {
      html_putf("<tr><td><a href=\"send\">&nbsp;%s</a></td></tr>", ms(m_http_sendsysop));
    }
    else
#endif
    {
      html_putf("<tr><td><a href=\"send\">&nbsp;%s</a></td></tr>", ms(m_http_send));
    }
#ifdef _GUEST
    if (strcmp(m.guestcall, login)) // Checktime/DIR NEWS gilt nicht fuer GUEST
#endif
    {
      html_putf("<tr><td><a href=\"cmd?cmd=d+n\">&nbsp;%s</a></td></tr>", ms(m_http_check));
      html_putf("<tr><td><a href=\"cmd?cmd=ct\">&nbsp;%s</a></td></tr>", ms(m_http_setchecktime));
    }
    html_putf("<tr><td><a href=\"cmd?cmd=c+300\">&nbsp;%s</a></td></tr>", ms(m_http_newestmails));
    html_putf("<tr><td><a href=\"cmd?cmd=d+b\">&nbsp;%s</a></td></tr>", ms(m_http_boards));
    html_putf("<tr><td><a href=\"cmd?cmd=d+baybox+-30\">&nbsp;%s</a></td></tr>", ms(m_http_baybox));
    html_putf("</table>");
    html_putf("<table width=\"140\" border=\"0\" cellpadding=\"0\" cellspacing=\"0\" id=\"menu\" align=\"center\">");
    html_putf("<tr><td class=\"rubrik\"><b>&nbsp;%s</b></td></tr>", ms(m_http_system));
    html_putf("<tr><td><a href=\"cmd?cmd=log\">&nbsp;%s</a></td></tr>", ms(m_http_loginstats));
    html_putf("<tr><td><a href=\"cmd?cmd=slog\">&nbsp;%s</a></td></tr>", ms(m_http_logging));
    html_putf("<tr><td><a href=\"cmd?cmd=st+f\">&nbsp;%s</a></td></tr>", ms(m_http_sfstats));
    html_putf("<tr><td><a href=\"cmd?cmd=d+-n+u+m\">&nbsp;%s</a></td></tr>", ms(m_http_stuck));
    html_putf("<tr><td><a href=\"cmd?cmd=p+-sfn\">&nbsp;%s</a></td></tr>", ms(m_http_unknownbbs));
    html_putf("<tr><td><a href=\"cmd?cmd=ps\">&nbsp;%s</a></td></tr>", ms(m_http_ps));
    html_putf("<tr><td><a href=\"cmd?cmd=u\">&nbsp;%s</a></td></tr>", ms(m_http_u));
    html_putf("<tr><td><a href=\"cmd?cmd=v\">&nbsp;%s</a></td></tr>", ms(m_http_ver));
    html_putf("</table>");
    put_design_links("", 1);   // Wahl der Ansicht als eigener Menueblock
    html_putf("<table width=\"140\" border=\"0\" cellpadding=\"0\" cellspacing=\"0\" id=\"menu\" align=\"center\">");
    html_putf("<tr><td class=\"rubrik\"><b>&nbsp;%s</b></td></tr>", ms(m_http_help));
    html_putf("<tr><td><a href=\"cmd?cmd=h+index\">&nbsp;%s</a></td></tr>", ms(m_http_helpindex));
    html_putf("<tr><td><a href=\"cmd?cmd=h+httpnewbie\">&nbsp;%s</a></td></tr>", ms(m_http_helpnewbies));
    strcpy(filename, "http/webmenu.");
    strcat(filename, ms(m_helpext));
    strlwr(filename);
    menuefile = s_fopen(filename, "lrt");
    if (! menuefile) menuefile = s_fopen("http/webmenu.gb", "lrt");
    if (! menuefile) menuefile = s_fopen("http/webmenu.dl", "lrt");
    if (menuefile)
    {
      html_putf("</table>");
      html_putf("<table width=\"140\" border=\"0\" cellpadding=\"0\" cellspacing=\"0\" id=\"menu\" align=\"center\">");
      while (fgets(menue_line, LINELEN, menuefile))
        html_putf("%s", menue_line);
      s_fclose(menuefile);
    }
    html_putf("</table></td>");
    html_putf("<td valign=\"middle\" bgcolor=\"#ffffff\" width=\"100%%\" height=\"50%%\"><br>");
    logofile = s_fopen("http/banner.gif", "srt");
    if (logofile)
    {
      s_fclose(logofile);
      html_putf("<center><img src=\"banner.gif\" height=\"60\" alt=\"\"></center><br>");
    }
    else
      html_putf("<br>");
    html_putf("</td></tr><tr></td></tr><tr>");
    html_putf("<td valign=\"top\" bgcolor=\"#e6e6e6\" width=\"100%%\" height=\"450\"><br>");
    html_putf("<table border=\"0\" cellpadding=\"0\" cellspacing=\"0\" width=\"100%%\"><tr>");
    html_putf("<td width=\"20\">&nbsp;&nbsp;</td>");
    html_putf("<td valign=\"top\" width=\"100%%\">");
  }
}

/*---------------------------------------------------------------------------*/

void httpd::put_css_footer (void)
//*************************************************************************
//
//*************************************************************************
{
  html_putf("<br></td><td width=\"20\"></td>");
  html_putf("</tr></table></td></tr>");
  html_putf("<tr><td bgcolor=\"#646B84\" class=\"leiste\">&nbsp;<span style=\"font-size:8pt\">%s</span></td>", datestr(ad_time(), 12));
  html_putf("<td align=\"center\" bgcolor=\"#646B84\" class=\"leiste\" style=\"font-size:8pt\">");
  html_putf("<a href=\"javascript:history.go(-1);\" onMouseOver=\"window.status='&nbsp;Zur&uuml;ck'; return true\" onMouseOut=\"window.status=''\">%s</a>&nbsp;", ms(m_http_goback));
  html_putf("<a href=\"#start\" onMouseOver=\"window.status='&nbsp;Nach oben'; return true\" onMouseOut=\"window.status=''\">%s</a>", ms(m_http_goup));
  html_putf("</td></tr></table></td></tr></table>");
}

/*---------------------------------------------------------------------------*/
/*  Modern responsive surface (DL4STE)                                      */
/*---------------------------------------------------------------------------*/

static void html_puts (const char *s)
//*************************************************************************
//
// Gibt einen (beliebig langen) festen Text als HTML-Code aus.
// Im Gegensatz zu html_putf gibt es keine Laengenbeschraenkung.
//
//*************************************************************************
{
  int ht = b->http;

  if (! ht || ! s) return;
  if ((m.tcpiptrace == 1) || (m.tcpiptrace == 8)) httplog("TX", (char *) s);
  b->http = 1;
  while (*s) putv(*(s++));
  b->http = ht;
}

/*---------------------------------------------------------------------------*/

static void html_putesc (const char *s)
//*************************************************************************
//
// Gibt einen Text mit HTML-Maskierung aus (fuer Benutzereingaben)
//
//*************************************************************************
{
  int ht = b->http;

  if (! ht || ! s) return;
  b->http = 1;
  while (*s)
  {
    switch (*s)
    {
      case '<':  html_puts("&lt;"); break;
      case '>':  html_puts("&gt;"); break;
      case '&':  html_puts("&amp;"); break;
      case '"':  html_puts("&quot;"); break;
      case '\'': html_puts("&#39;"); break;
      default:   putv(*s);
    }
    s++;
  }
  b->http = ht;
}

/*---------------------------------------------------------------------------*/

static int modern_de (void)
//*************************************************************************
//
// 1 wenn der Benutzer eine deutschsprachige Sprachdatei nutzt
//
//*************************************************************************
{
  char *l = u->sprache;

  if (! l) return 0;
  if (toupper(l[0]) == 'D' && toupper(l[1]) == 'L') return 1; // DL, DLA
  if (! stricmp(l, "BAY") || ! stricmp(l, "BW")) return 1;
  return 0;
}

#define LNG(de, en) (modern_de() ? (de) : (en))

/*---------------------------------------------------------------------------*/

static int http_file_exists (const char *name)
//*************************************************************************
//
//*************************************************************************
{
  FILE *f = s_fopen((char *) name, "srt");

  if (! f) return 0;
  s_fclose(f);
  return 1;
}

/*---------------------------------------------------------------------------*/

static int cur_aurora = 0;   // aktuelle Seite im Aurora-Design
static int cur_klar = 0;     // aktuelle Seite im Design "Klar"

static const char *aurora_icon (const char *name)
//*************************************************************************
//
// SVG-Pfade der Symbole (eigene, einfache Strichzeichnungen)
//
//*************************************************************************
{
  static const struct { const char *n, *d; } tab[] =
  {
    { "inbox", "M3 13h5l2 3h4l2-3h5M5 5h14l2 8v6H3v-6z" },
    { "mail",  "M3 6h18v12H3zM3 7l9 6 9-6" },
    { "edit",  "M4 20h4L19 9l-4-4L4 16zM14 6l4 4" },
    { "layers","M12 3l9 5-9 5-9-5zM3 13l9 5 9-5" },
    { "spark", "M12 3v4M12 17v4M3 12h4M17 12h4M6 6l2.5 2.5M15.5 15.5L18 18M6 18l2.5-2.5M15.5 8.5L18 6" },
    { "news",  "M5 4h12v16H7a2 2 0 0 1-2-2zM17 8h2v10a2 2 0 0 1-2 2M8 8h6M8 12h6M8 16h4" },
    { "clock", "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM12 7v5l3 2" },
    { "users", "M9 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM2 21a7 7 0 0 1 14 0M16 3a4 4 0 0 1 0 8M22 21a7 7 0 0 0-5-6.7" },
    { "list",  "M8 6h13M8 12h13M8 18h13M3 6h.01M3 12h.01M3 18h.01" },
    { "share", "M4 12h12M12 6l6 6-6 6M20 4v16" },
    { "alert", "M12 3l10 18H2zM12 10v4M12 17v.01" },
    { "globe", "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM3 12h18M12 3c3 3 3 15 0 18M12 3c-3 3-3 15 0 18" },
    { "cpu",   "M7 7h10v10H7zM10 3v4M14 3v4M10 17v4M14 17v4M3 10h4M3 14h4M17 10h4M17 14h4" },
    { "info",  "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM12 11v6M12 7v.01" },
    { "help",  "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM9.5 9a2.5 2.5 0 0 1 5 0c0 2-2.5 2-2.5 4M12 17v.01" },
    { "book",  "M4 5a2 2 0 0 1 2-2h14v16H6a2 2 0 0 0-2 2zM4 5v16" },
    { "out",   "M15 4h4v16h-4M10 8l-4 4 4 4M6 12h10" },
    { "swap",  "M4 8h14l-4-4M20 16H6l4 4" },
    { "home",  "M3 11l9-7 9 7v9h-6v-6H9v6H3z" },
    { "menu",  "M4 6h16M4 12h16M4 18h16" },
    { "link",  "M10 14a4 4 0 0 0 6 0l3-3a4 4 0 0 0-6-6l-1 1M14 10a4 4 0 0 0-6 0l-3 3a4 4 0 0 0 6 6l1-1" },
    { "login", "M9 4H5v16h4M14 8l4 4-4 4M18 12H8" },
    { "plus",  "M12 5v14M5 12h14" },
    { NULL, NULL }
  };
  int i;

  for (i = 0; tab[i].n; i++)
    if (! strcmp(tab[i].n, name)) return tab[i].d;
  return tab[0].d;
}

static void put_icon (const char *name)
//*************************************************************************
//
//*************************************************************************
{
  html_puts("<i class=\"ic\"><svg viewBox=\"0 0 24 24\" aria-hidden=\"true\">"
            "<path d=\"");
  html_puts(aurora_icon(name));
  html_puts("\"/></svg></i>");
}

static const char *icon_for (const char *href)
//*************************************************************************
//
//*************************************************************************
{
  static const struct { const char *h, *i; } tab[] =
  {
    { "/cmd?cmd=d+n", "inbox" },   { "/cmd?cmd=d+-20", "mail" },
    { "/send", "edit" },           { "/cmd?cmd=c+300", "spark" },
    { "/cmd?cmd=d+baybox", "news" }, { "/cmd?cmd=d+b", "layers" },
    { "/cmd?cmd=ct", "clock" },    { "/cmd?cmd=log", "users" },
    { "/cmd?cmd=slog", "list" },   { "/cmd?cmd=st+f", "share" },
    { "/cmd?cmd=d+-n", "alert" },  { "/cmd?cmd=p+", "globe" },
    { "/cmd?cmd=ps", "cpu" },      { "/cmd?cmd=u", "users" },
    { "/cmd?cmd=v", "info" },      { "/cmd?cmd=h+index", "help" },
    { "/cmd?cmd=h+", "book" },     { "/logout", "out" },
    { "/cmd?cmd=a+ht", "swap" },   { "/userlogin", "login" },
    { "/ask", "plus" },
    { NULL, NULL }
  };
  int i;

  for (i = 0; tab[i].h; i++)
    if (! strncmp(href, tab[i].h, strlen(tab[i].h))) return tab[i].i;
  return "link";
}

static void modern_link (const char *href, const char *label)
//*************************************************************************
//
//*************************************************************************
{
  html_puts("<a href=\"");
  html_puts(href);
  html_puts("\">");
  if (cur_aurora)
  {
    put_icon(icon_for(href));
    html_puts("<span>");
  }
  html_puts(label);
  if (cur_aurora) html_puts("</span>");
  html_puts("</a>\n");
}

static void put_box_badge (void)
//*************************************************************************
//
// Rundes Abzeichen mit dem Suffix des Boxrufzeichens (z.B. "FFL")
//
//*************************************************************************
{
  char bad[4];
  const char *p = m.boxname;
  int i;

  while (*p && ! isdigit((unsigned char) *p)) p++;
  if (*p) p++; else p = m.boxname;
  for (i = 0; i < 3 && p[i]; i++) bad[i] = p[i];
  bad[i] = 0;
  html_putf("<span class=\"logo\">%s</span>", bad);
}

/*---------------------------------------------------------------------------*/

void httpd::generate_modern_css (void)
//*************************************************************************
//
// Erzeugt http/modern.css, falls die Datei noch nicht existiert.
// Eine vorhandene Datei (ggf. vom Sysop angepasst) wird nie ueberschrieben.
//
//*************************************************************************
{
  FILE *cssfile;
  int i;

  generate_legal_pages();
  if (! http_file_exists("http/aurora.css")
      && (cssfile = s_fopen("http/aurora.css", "sat")) != NULL)
  {
    for (i = 0; aurora_css_default[i]; i++)
      fputs(aurora_css_default[i], cssfile);
    s_fclose(cssfile);
    trace(report, "generate_css", "default http/aurora.css created");
  }
  if (! http_file_exists("http/klar.css")
      && (cssfile = s_fopen("http/klar.css", "sat")) != NULL)
  {
    for (i = 0; klar_css_default[i]; i++)
      fputs(klar_css_default[i], cssfile);
    s_fclose(cssfile);
    trace(report, "generate_css", "default http/klar.css created");
  }
  if (http_file_exists("http/modern.css")) return;
  cssfile = s_fopen("http/modern.css", "sat");
  if (! cssfile) return;
  for (i = 0; modern_css_default[i]; i++)
    fputs(modern_css_default[i], cssfile);
  s_fclose(cssfile);
  trace(report, "generate_css", "default http/modern.css created");
}

/*---------------------------------------------------------------------------*/

int httpd::is_guest (void)
//*************************************************************************
//
//*************************************************************************
{
#ifdef _GUEST
  return ! strcmp(m.guestcall, login);
#else
  return 0;
#endif
}

/*---------------------------------------------------------------------------*/

void httpd::put_modern_head (char *title)
//*************************************************************************
//
// HTML5-Kopf der modernen Oberflaeche
//
//*************************************************************************
{
  html_puts("<!DOCTYPE html>\n");
  html_putf("<html lang=\"%s\"><head>\n", LNG("de", "en"));
  html_puts("<meta charset=\"iso-8859-1\">\n"
            "<meta name=\"viewport\" content=\"width=device-width, "
            "initial-scale=1\">\n"
            "<meta name=\"color-scheme\" content=\"light dark\">\n"
            "<meta name=\"format-detection\" content=\"telephone=no\">\n");
  if (m.httprobots)
  {
    html_puts("<meta name=\"robots\" content=\"index,follow\">\n");
    html_putf("<meta name=\"description\" content=\"Packet Radio Mailbox %s\">\n",
              m.boxname);
  }
  else
    html_puts("<meta name=\"robots\" content=\"noindex,nofollow\">\n");
  html_putf("<title>%s - ", m.boxname);
  html_putesc(title);
  cur_aurora = (httpsurface == HTTP_AURORA);
  cur_klar = (httpsurface == HTTP_KLAR);
  if (cur_klar)
    html_puts("</title>\n<link rel=\"stylesheet\" href=\"/klar.css\">\n");
  else if (cur_aurora)
    html_puts("</title>\n<meta name=\"theme-color\" content=\"#4f46e5\">\n"
              "<link rel=\"stylesheet\" href=\"/aurora.css\">\n");
  else
    html_puts("</title>\n<link rel=\"stylesheet\" href=\"/modern.css\">\n");
  if (http_file_exists("http/favicon.png"))
    html_puts("<link rel=\"icon\" href=\"/favicon.png\">\n"
              "<link rel=\"apple-touch-icon\" href=\"/favicon.png\">\n");
  else if (http_file_exists("http/logo.gif"))
    html_puts("<link rel=\"icon\" href=\"/logo.gif\">\n");
  html_puts(cur_klar ? "</head>\n<body class=\"klar\">\n"
            : cur_aurora ? "</head>\n<body class=\"aurora\">\n"
                         : "</head>\n<body class=\"modern\">\n");
}

/*---------------------------------------------------------------------------*/

void httpd::put_modern_homepage (void)
//*************************************************************************
//
// Kopfleiste, Menue und Befehlszeile der modernen Oberflaeche
//
//*************************************************************************
{
  FILE *f;
  char line[LINELEN+1];
  char cmdval[60];
  char *sep;
  int guest = is_guest();

  cur_klar = (httpsurface == HTTP_KLAR);
  b->httprows = cur_klar;
  *cmdval = 0;
  if (! stricmp(uri, "/cmd")) get_postarea("cmd=", cmdval, 59);
  if (cur_klar)
  {
    // Design "Klar": Kopf, wenige Hauptpunkte, alles Weitere unter "Mehr"
    int tab = 0;
    if (! strcmp(uri, "/")) tab = 1;
    else if (! strnicmp(cmdval, "d -20", 5) || ! stricmp(cmdval, "d n")) tab = 2;
    else if (! strnicmp(cmdval, "c ", 2)) tab = 3;
    else if (! stricmp(cmdval, "d b")) tab = 4;
    cur_aurora = 0;
    html_puts("<input type=\"checkbox\" id=\"navtgl\" class=\"navtgl\">\n"
              "<header class=\"bar\">\n<a class=\"brand\" href=\"/\">");
    if (http_file_exists("http/logo.gif"))
      html_puts("<img src=\"/logo.gif\" alt=\"\">");
    html_putf("<span><b>%s</b>", m.boxname);
    html_putf("<small>%s</small></span></a>\n", m.boxheader);
    if (guest)
    { // Gaeste: Anmelden deutlich sichtbar oben rechts
      html_putf("<span class=\"who\">%s</span>\n",
                LNG("Du liest als Gast", "You are reading as guest"));
      html_putf("<a class=\"write\" href=\"%s\">",
                m.httpguestfirst ? "/userlogin" : "/logout");
      put_icon("login");
      html_putf("%s</a>\n", LNG("Anmelden", "Log in"));
    }
    else
    {
      html_putf("<span class=\"who\">%s <b>%s</b></span>\n",
                LNG("Angemeldet:", "Logged in:"), u->call);
      html_puts("<a class=\"write alt\" href=\"/send\">");
      put_icon("edit");
      html_putf("%s</a>\n", LNG("Schreiben", "Write"));
      html_puts("<a class=\"write\" href=\"/logout\">");
      put_icon("out");
      html_putf("%s</a>\n", LNG("Abmelden", "Log out"));
    }
    html_puts("</header>\n<nav class=\"tabs\"><div>");
    html_putf("<a href=\"/\"%s>Start</a>", tab == 1 ? " class=\"on\"" : "");
    if (! guest)
      html_putf("<a href=\"/cmd?cmd=d+-20\"%s>%s</a>",
                tab == 2 ? " class=\"on\"" : "", LNG("Eingang", "Inbox"));
    html_putf("<a href=\"/cmd?cmd=c+300\"%s>%s</a>",
              tab == 3 ? " class=\"on\"" : "", LNG("Neues", "News"));
    html_putf("<a href=\"/cmd?cmd=d+b\"%s>%s</a>",
              tab == 4 ? " class=\"on\"" : "", LNG("Rubriken", "Boards"));
    html_putf("<label for=\"navtgl\">%s</label></div></nav>\n",
              LNG("Mehr", "More"));
  }
  else
  {
  // Kopfleiste
  html_puts("<input type=\"checkbox\" id=\"navtgl\" class=\"navtgl\">\n"
            "<header class=\"bar\">\n");
  cur_aurora = (httpsurface == HTTP_AURORA);
  if (cur_aurora)
  {
    html_putf("<label for=\"navtgl\" class=\"burger\" title=\"%s\">",
              LNG("Men&uuml;", "Menu"));
    put_icon("menu");
    html_puts("</label>\n");
  }
  else
    html_putf("<label for=\"navtgl\" class=\"burger\" title=\"%s\">&#9776;</label>\n",
              LNG("Men&uuml;", "Menu"));
  html_puts("<a class=\"brand\" href=\"/\">");
  if (http_file_exists("http/logo.gif"))
    html_puts("<img src=\"/logo.gif\" alt=\"\">");
  else if (cur_aurora)
    put_box_badge();
  if (cur_aurora)
  {
    html_putf("<span><b>%s</b>", m.boxname);
    html_putf("<small>%s</small></span></a>\n", m.boxheader);
  }
  else
  {
    html_putf("<b>%s</b>", m.boxname);
    html_putf("<small>%s</small></a>\n", m.boxheader);
  }
  html_putf("<span class=\"who\">%s</span>\n</header>\n", u->call);

  }
  // Menue
  html_puts("<div class=\"layout\">\n<nav class=\"side\">\n");
  if (cur_klar)
  {
    html_puts("<form class=\"cmd\" method=\"get\" action=\"/cmd\">"
              "<input name=\"cmd\" autocapitalize=\"off\" autocomplete=\"off\" "
              "autocorrect=\"off\" spellcheck=\"false\" enterkeyhint=\"go\" value=\"");
    html_putesc(cmdval);
    html_putf("\" placeholder=\"%s\" aria-label=\"%s\">",
              LNG("Mailbox-Befehl, z.B. d b", "Mailbox command, e.g. d b"),
              LNG("Befehl", "Command"));
    html_putf("<button type=\"submit\">%s</button></form>\n",
              LNG("Ausf&uuml;hren", "Run"));
  }
  html_putf("<h3>%s</h3>\n", LNG("Nachrichten", "Mail"));
  if (cur_klar)
  { // die Hauptpunkte stehen schon oben in der Leiste
    if (! guest)
    {
      modern_link("/send", LNG("Nachricht schreiben", "Write mail"));
      modern_link("/cmd?cmd=d+n", LNG("Nur ungelesene Post", "Unread mail only"));
    }
  }
  else
  {
  if (! guest)
  {
    modern_link("/cmd?cmd=d+n", LNG("Neue Nachrichten", "New mail"));
    modern_link("/cmd?cmd=d+-20", LNG("Meine Nachrichten", "My mail"));
    modern_link("/send", LNG("Nachricht schreiben", "Write mail"));
  }
  else
    modern_link("/send", LNG("Nachricht an Sysop", "Mail to sysop"));
  modern_link("/cmd?cmd=c+300", LNG("Neueste Bulletins", "Newest bulletins"));
  modern_link("/cmd?cmd=d+b", LNG("Rubriken", "Boards"));
  }
  modern_link("/cmd?cmd=d+baybox+-30", LNG("OpenBCM-News", "OpenBCM news"));
  if (! guest)
    modern_link("/cmd?cmd=ct", LNG("Checkzeit setzen", "Set check time"));

  html_putf("<h3>%s</h3>\n", LNG("System", "System"));
  modern_link("/cmd?cmd=log", LNG("Letzte Logins", "Recent logins"));
  modern_link("/cmd?cmd=slog", LNG("Systemlog", "System log"));
  modern_link("/cmd?cmd=st+f", LNG("Forward-Status", "Forward status"));
  modern_link("/cmd?cmd=d+-n+u+m", LNG("H&auml;ngende Nachrichten", "Stuck mail"));
  modern_link("/cmd?cmd=p+-sfn", LNG("Unbekannte Boxen", "Unknown BBS"));
  modern_link("/cmd?cmd=ps", LNG("Prozesse", "Processes"));
  modern_link("/cmd?cmd=u", LNG("Benutzer online", "Users online"));
  modern_link("/cmd?cmd=v", "Version");

  html_putf("<h3>%s</h3>\n", LNG("Hilfe", "Help"));
  modern_link("/cmd?cmd=h+index", LNG("Hilfe-Index", "Help index"));
  modern_link("/cmd?cmd=h+httpnewbie", LNG("F&uuml;r Einsteiger", "For newbies"));

  // Eigene Menuepunkte des Sysops: http/modernmenu.txt
  // Format je Zeile: Bezeichnung|Adresse   (# = Kommentar,
  //                  "== Titel" beginnt eine neue Gruppe)
  f = s_fopen("http/modernmenu.txt", "lrt");
  if (f)
  {
    while (fgets(line, LINELEN, f))
    {
      cut_blanktab(line);
      sep = line + strlen(line);
      while (sep > line && (sep[-1] == '\n' || sep[-1] == '\r')) *--sep = 0;
      if (! *line || *line == '#') continue;
      if (! strncmp(line, "==", 2))
      {
        html_puts("<h3>");
        html_putesc(line[2] == ' ' ? line + 3 : line + 2);
        html_puts("</h3>\n");
        continue;
      }
      sep = strchr(line, '|');
      if (! sep) continue;
      *sep++ = 0;
      html_puts("<a href=\"");
      html_putesc(sep);
      html_puts("\">");
      html_putesc(line);
      html_puts("</a>\n");
    }
    s_fclose(f);
  }

  // Bestehende Menuedatei der klassischen CSS-Ansicht (http/webmenu.<sprache>)
  // ebenfalls anzeigen: alle Links daraus uebernehmen
  {
    char fname[30];
    char *a, *e, *p;
    int head = 0;

    snprintf(fname, sizeof(fname), "http/webmenu.%s", ms(m_helpext));
    strlwr(fname);
    f = s_fopen(fname, "lrt");
    if (! f) f = s_fopen("http/webmenu.gb", "lrt");
    if (! f) f = s_fopen("http/webmenu.dl", "lrt");
    if (f)
    {
      static char wm[4096];
      int n = fread(wm, 1, sizeof(wm) - 1, f);
      wm[n > 0 ? n : 0] = 0;
      for (p = wm; *p; p++)
        if (*p == '\r' || *p == '\n' || *p == '\t') *p = ' ';
      {
        p = wm;
        while ((a = stristr(p, "<a ")) != NULL
               && (e = stristr(a, "</a>")) != NULL)
        {
          e += 4;
          { // Impressum/Datenschutz stehen schon in der Fusszeile
            char c0 = *e;
            *e = 0;
            int legal = stristr(a, "impressum") || stristr(a, "imprint")
                        || stristr(a, "datenschutz") || stristr(a, "privacy");
            *e = c0;
            if (legal)
            {
              p = e;
              continue;
            }
          }
          if (! head)
          {
            html_putf("<h3>%s</h3>\n", LNG("Weitere", "More"));
            head = 1;
          }
          char c = *e;
          *e = 0;
          // "&nbsp;" am Anfang des Linktextes entfernen
          char *gt = strchr(a, '>');
          if (gt && ! strncmp(gt + 1, "&nbsp;", 6))
          {
            *(gt + 1) = 0;
            html_puts(a);
            html_puts(gt + 7);
          }
          else
            html_puts(a);
          html_puts("\n");
          *e = c;
          p = e;
        }
      }
      s_fclose(f);
    }
  }

  html_putf("<h3>%s</h3>\n", LNG("Konto", "Account"));
#ifdef _GUEST
  if (guest)
  {
    if (m.httpguestfirst)
      modern_link("/userlogin", LNG("Anmelden", "Log in"));
    if (m.httpaccount && (isamprnet(b->peerip) == 0))
      modern_link("/ask", LNG("Zugang anlegen", "Create account"));
  }
#endif
  modern_link("/logout", LNG("Abmelden", "Log out"));
  html_puts("</nav>\n<main>\n");

  // Befehlszeile, zuletzt ausgefuehrter Befehl bleibt stehen
  if (! cur_klar)
  {
  html_puts("<form class=\"cmd\" method=\"get\" action=\"/cmd\">"
            "<input name=\"cmd\" autocapitalize=\"off\" autocomplete=\"off\" "
            "autocorrect=\"off\" spellcheck=\"false\" enterkeyhint=\"go\" value=\"");
  html_putesc(cmdval);
  html_putf("\" placeholder=\"%s\" aria-label=\"%s\">",
            LNG("Befehl, z.B. d b", "Command, e.g. d b"),
            LNG("Befehl", "Command"));
  html_putf("<button type=\"submit\">%s</button></form>\n",
            LNG("Ausf&uuml;hren", "Run"));
  }

  // Startseite: Design "Klar" mit wenigen, grossen Eintraegen
  if (cur_klar && ! strcmp(uri, "/"))
  {
    if (guest)
      html_putf("<section class=\"hello\"><h1>%s</h1>",
                LNG("Willkommen!", "Welcome!"));
    else
      html_putf("<section class=\"hello\"><h1>%s, %s!</h1>", LNG("Hallo", "Hello"),
                *u->name ? u->name : u->call);
    html_putf("<p>%s</p></section>\n",
              LNG("Was m&ouml;chtest du tun?", "What would you like to do?"));
    html_puts("<div class=\"tiles\">\n");
    if (! guest)
    {
      html_puts("<a href=\"/cmd?cmd=d+-20\">"); put_icon("inbox");
      html_putf("%s<small>%s</small></a>\n", LNG("Meine Nachrichten", "My mail"),
                LNG("Post lesen, die an dich geschickt wurde", "Read mail sent to you"));
    }
    html_puts("<a href=\"/cmd?cmd=c+300\">"); put_icon("spark");
    html_putf("%s<small>%s</small></a>\n", LNG("Neues aus den Rubriken", "Newest bulletins"),
              LNG("Die neuesten Beitr&auml;ge aller Rubriken", "The latest posts of all boards"));
    html_puts("<a href=\"/cmd?cmd=d+b\">"); put_icon("layers");
    html_putf("%s<small>%s</small></a>\n", LNG("Rubriken", "Boards"),
              LNG("Nach Themen st&ouml;bern", "Browse by topic"));
    html_puts("<a href=\"/send\">"); put_icon("edit");
    if (guest)
      html_putf("%s<small>%s</small></a>\n", LNG("Nachricht an den Sysop", "Mail to sysop"),
                LNG("Frage oder Zugang anfordern", "Ask a question or request access"));
    else
      html_putf("%s<small>%s</small></a>\n", LNG("Nachricht schreiben", "Write mail"),
                LNG("An ein Rufzeichen oder in eine Rubrik", "To a callsign or a board"));
    html_puts("<a href=\"/cmd?cmd=h+httpnewbie\">"); put_icon("help");
    html_putf("%s<small>%s</small></a>\n", LNG("Hilfe", "Help"),
              LNG("Erste Schritte in der Mailbox", "First steps in the mailbox"));
    html_puts("</div>\n");
    f = s_fopen("http/modernhome.html", "lrt");
    if (f)
    {
      html_puts("<div class=\"card\">\n");
      while (fgets(line, LINELEN, f)) html_puts(line);
      s_fclose(f);
      html_puts("</div>\n");
    }
  }
  else
  // Startseite: Schnellzugriff und optionaler Begruessungstext
  if (! strcmp(uri, "/"))
  {
    if (cur_aurora)
    {
      html_puts("<section class=\"hero\">");
      html_putf("<h1>%s, %s</h1>", LNG("Hallo", "Hello"),
                *u->name ? u->name : u->call);
      html_putf("<p>%s &middot; %s</p></section>\n", m.boxname, m.boxheader);
    }
    html_puts("<div class=\"tiles\">\n");
    if (! guest)
    {
      html_puts("<a href=\"/cmd?cmd=d+n\">");
      if (cur_aurora) put_icon("inbox");
      html_putf("%s<small>d n</small></a>\n", LNG("Neue Nachrichten", "New mail"));
      html_puts("<a href=\"/send\">");
      if (cur_aurora) put_icon("edit");
      html_putf("%s<small>send</small></a>\n", LNG("Schreiben", "Write"));
    }
    html_puts("<a href=\"/cmd?cmd=c+300\">");
    if (cur_aurora) put_icon("spark");
    html_putf("%s<small>c 300</small></a>\n", LNG("Neueste", "Newest"));
    html_puts("<a href=\"/cmd?cmd=d+b\">");
    if (cur_aurora) put_icon("layers");
    html_putf("%s<small>d b</small></a>\n", LNG("Rubriken", "Boards"));
    html_puts("<a href=\"/cmd?cmd=h+index\">");
    if (cur_aurora) put_icon("help");
    html_putf("%s<small>h index</small></a>\n", LNG("Hilfe", "Help"));
    html_puts("</div>\n");
    f = s_fopen("http/modernhome.html", "lrt");
    if (f)
    {
      html_puts("<div class=\"card\">\n");
      while (fgets(line, LINELEN, f)) html_puts(line);
      s_fclose(f);
      html_puts("</div>\n");
    }
  }
}

/*---------------------------------------------------------------------------*/

void httpd::put_modern_footer (void)
//*************************************************************************
//
// Fusszeile mit Datenschutz-/Cookie-Hinweis
//
//*************************************************************************
{
  html_puts("</main>\n</div>\n");
  if (cur_aurora)
  {
    html_puts("<label for=\"navtgl\" class=\"scrim\"></label>\n"
              "<nav class=\"tabbar\">");
    html_puts("<a href=\"/\">"); put_icon("home");
    html_putf("%s</a>", LNG("Start", "Home"));
    html_puts("<a href=\"/cmd?cmd=d+n\">"); put_icon("inbox");
    html_putf("%s</a>", LNG("Neu", "New"));
    html_puts("<a href=\"/send\" class=\"new\">"); put_icon("edit");
    html_putf("%s</a>", LNG("Schreiben", "Write"));
    html_puts("<a href=\"/cmd?cmd=d+b\">"); put_icon("layers");
    html_putf("%s</a>", LNG("Rubriken", "Boards"));
    html_puts("<label for=\"navtgl\">"); put_icon("menu");
    html_putf("%s</label></nav>\n", LNG("Men&uuml;", "Menu"));
  }
  html_puts("<footer class=\"foot\">\n");
  html_putf("<div>%s &middot; " STD_BOXHEADER " " VNUMMER " &middot; %s</div>\n",
            m.boxname, datestr(ad_time(), 12));
  html_putf("<details><summary>%s</summary>\n<p>",
            LNG("Datenschutz &amp; Cookies", "Privacy &amp; cookies"));
  if (m.httpcookie)
  {
    if (modern_de())
    {
      html_putf("Diese Mailbox speichert nur ein technisch notwendiges "
                "Anmelde-Cookie (Name &bdquo;%s&ldquo;), ", m.boxname);
      html_puts("damit du angemeldet bleibst. Es enth&auml;lt Rufzeichen "
                "und Passwort, l&auml;uft nach etwa 30 Tagen ab und wird "
                "beim Abmelden gel&ouml;scht. ");
      html_puts("Wer als Gast unten eine andere Ansicht w&auml;hlt, bekommt "
                "daf&uuml;r ein Sitzungs-Cookie (&bdquo;bcmview&ldquo;) mit "
                "der Nummer der Ansicht; es verschwindet beim Schlie&szlig;en "
                "des Browsers. ");
      html_puts("Es gibt keine Tracking-, Statistik- oder Werbe-Cookies "
                "und keine Inhalte von Drittanbietern. ");
      html_puts("F&uuml;r technisch notwendige Cookies ist keine "
                "Einwilligung n&ouml;tig (&sect; 25 Abs. 2 TDDDG, "
                "Art. 5 Abs. 3 ePrivacy-Richtlinie).");
    }
    else
    {
      html_putf("This mailbox only stores one strictly necessary login "
                "cookie (name &ldquo;%s&rdquo;) ", m.boxname);
      html_puts("to keep you logged in. It contains callsign and password, "
                "expires after about 30 days and is deleted when you log out. ");
      html_puts("Guests who pick another view below get a session cookie "
                "(&ldquo;bcmview&rdquo;) holding the number of that view; it "
                "disappears when the browser is closed. ");
      html_puts("There are no tracking, statistics or advertising cookies "
                "and no third-party content.");
    }
  }
  else
    html_puts(LNG("Diese Mailbox setzt keine Cookies. Die Anmeldung "
                  "merkt sich nur dein Browser bis zum Schlie&szlig;en.",
                  "This mailbox does not set any cookies. Only your browser "
                  "remembers the login until it is closed."));
  html_puts("</p>\n</details>\n");
  put_modern_legal_links();
  put_design_links("");
  html_puts("</footer>\n");
}

/*---------------------------------------------------------------------------*/

void httpd::put_modern_error (char *phrase)
//*************************************************************************
//
// Fehler-, Anmelde- und Abmeldeseite der modernen Oberflaeche.
// Das Stylesheet wird inline mitgeschickt, da /modern.css vor der
// Anmeldung nicht abrufbar ist.
//
//*************************************************************************
{
  char guestpw_[NAMELEN+5];
  int klar = (httpsurface == HTTP_KLAR || m.defhttpsurface == HTTP_KLAR);
  int aurora = (klar || httpsurface == HTTP_AURORA
                || m.defhttpsurface == HTTP_AURORA);

  html_puts("<!DOCTYPE html>\n<html><head><meta charset=\"iso-8859-1\">\n"
            "<meta name=\"viewport\" content=\"width=device-width, "
            "initial-scale=1\">\n"
            "<meta name=\"robots\" content=\"noindex,nofollow\">\n");
  html_putf("<title>%s</title>\n", m.boxname);
  if (aurora)
  {
    if (klar)
      html_puts("<link rel=\"stylesheet\" href=\"/klar.css\">\n"
                "</head>\n<body class=\"klar\"><div class=\"auth\">"
                "<div class=\"box\">\n");
    else
    html_puts("<meta name=\"theme-color\" content=\"#4f46e5\">\n"
              "<link rel=\"stylesheet\" href=\"/aurora.css\">\n"
              "</head>\n<body class=\"aurora\"><div class=\"auth\">"
              "<div class=\"box\">\n");
    put_box_badge();
    html_putf("<h1>%s</h1>\n<p><small>%s</small></p>\n", m.boxname, m.boxheader);
  }
  else
  {
  html_puts("<style>:root{color-scheme:light dark}"
            "body{margin:0;padding:0 1rem;font:16px/1.5 system-ui,-apple-system,"
            "\"Segoe UI\",Roboto,Arial,sans-serif;background:#f4f6f9;"
            "color:#1c2330}"
            ".box{max-width:34rem;margin:3rem auto;padding:1.5rem;"
            "background:#fff;border:1px solid #d9dee7;border-radius:10px}"
            "h1{margin:0 0 1rem;font-size:1.4rem;color:#1f6feb}"
            ".btn{display:inline-block;padding:.6rem 1.1rem;border-radius:10px;"
            "background:#1f6feb;color:#fff;text-decoration:none;"
            "font-weight:600}"
            "small{color:#5b6474}"
            "button.sec{background:#d9dee7;color:#1c2330}"
            ".guest{margin-top:.8rem}"
            "label{display:grid;gap:.2rem;margin:.6rem 0;font-weight:600}"
            "input{font:inherit;padding:.55rem .7rem;border:1px solid #d9dee7;"
            "border-radius:10px;background:inherit;color:inherit}"
            "button{font:inherit;font-weight:600;padding:.6rem 1.1rem;border:0;"
            "border-radius:10px;background:#1f6feb;color:#fff;cursor:pointer;"
            "margin-top:.4rem}"
            ".err{color:#cf222e}.ok{color:#1a7f37}"
            ".legal{max-width:34rem;margin:-2rem auto 2rem;text-align:center;"
            "font-size:.9rem}.legal a{color:#5b6474}"
            "@media(prefers-color-scheme:dark){body{background:#0d1117;"
            "color:#e6edf3}.box{background:#161b22;border-color:#30363d}"
            "h1{color:#58a6ff}}</style>\n");
  html_puts("</head>\n<body><div class=\"box\">\n");
  html_putf("<h1>%s</h1>\n", m.boxname);
  }
  if (status == 503)
  {
    html_puts("<p>");
    html_putf(ms(m_maintenance), m.boxname);
    html_puts("</p>\n");
  }
  else if (logout && modern_formlogin())
  {
    html_puts("<p class=\"ok\"><b>Du bist abgemeldet.</b><br>"
              "<small>You are logged out.</small></p>\n");
    put_modern_loginform();
  }
  else if (logout)
  {
    html_puts("<p><b>Abgemeldet.</b> Das Anmelde-Cookie wurde gel&ouml;scht. "
              "Bitte alle Browserfenster schlie&szlig;en, damit auch der "
              "Browser die Anmeldung vergisst.</p>\n");
    html_puts("<p><small>Logged out. The login cookie has been removed. "
              "Close all browser windows so the browser forgets the "
              "login as well.</small></p>\n");
    html_puts("<p><a class=\"btn\" href=\"/\">Neu anmelden / Log in</a></p>\n");
  }
  else if (status == 401 && modern_formlogin())
  {
    if (formlogin)
      html_puts("<p class=\"err\"><b>Rufzeichen oder Passwort falsch.</b><br>"
                "<small>Wrong callsign or password.</small></p>\n");
    put_modern_loginform();
  }
  else if (status == 401)
  {
    html_puts("<p><b>Anmeldung erforderlich.</b> Bitte mit Rufzeichen und "
              "Mailbox-Passwort anmelden.</p>\n"
              "<p><small>Login required. Please log in with your callsign "
              "and mailbox password.</small></p>\n");
#ifdef _GUEST
    if (strcmp(m.guestcall, "OFF"))
    {
      get_ttypw(m.guestcall, guestpw_);
      if (strlen(guestpw_) > 1)
        html_putf("<p><small>Voller Zugang / full access: Sysop %s"
                  "</small></p>\n", m.sysopcall);
    }
#endif
    html_puts("<p><a class=\"btn\" href=\"/\">Anmelden / Log in</a></p>\n");
  }
  else
  {
    html_putf("<p><b>%s (%d)</b></p>\n", phrase, status);
    html_puts("<p>Bei der Anfrage ist ein Fehler aufgetreten.<br>"
              "<small>An error occurred while processing your query."
              "</small></p>\n"
              "<p><a class=\"btn\" href=\"/\">Startseite / Home</a></p>\n");
  }
  if (aurora)
  {
    put_modern_legal_links();
    html_puts("<p class=\"legal\"><small>" STD_BOXHEADER " " VNUMMER
              "</small></p>\n</div></div></body></html>\n");
    return;
  }
  html_puts("<p><small>" STD_BOXHEADER " " VNUMMER "</small></p>\n");
  html_puts("</div>\n");
  put_modern_legal_links();
  html_puts("</body></html>\n");
}

/*---------------------------------------------------------------------------*/

void httpd::put_modern_sendform (char *to, char *lt, char *subj, char *read_)
//*************************************************************************
//
//*************************************************************************
{
  html_putf("<h1>%s</h1>\n", LNG("Nachricht schreiben", "Write mail"));
  html_puts("<form class=\"form card\" method=\"post\" action=\"/sendok\">\n"
            "<div class=\"row\">\n");
  html_putf("<label>%s", LNG("An", "To"));
  if (! strcmp(to, m.sysopcall) && m.httpshowsysopcall)
  {
    html_putf(" <span>%s</span><input type=\"hidden\" name=\"to\" value=\"%s\">",
              to, to);
  }
  else
  {
    html_puts("<input type=\"text\" name=\"to\" autocapitalize=\"characters\" "
              "autocomplete=\"off\" spellcheck=\"false\" required "
              "placeholder=\"DB1ABC / ALLE @ DL\" value=\"");
    if (strcmp(to, m.sysopcall)) html_putesc(to);
    html_puts("\">");
  }
  html_puts("</label>\n");
  html_putf("<label>%s<input type=\"text\" name=\"life\" inputmode=\"numeric\" "
            "value=\"", LNG("Lebensdauer (Tage)", "Lifetime (days)"));
  html_putesc(lt);
  html_puts("\"></label>\n</div>\n");
  html_putf("<label>%s<input type=\"text\" name=\"subj\" maxlength=\"79\" "
            "required value=\"", LNG("Titel", "Subject"));
  html_putesc(subj);
  html_puts("\"></label>\n");
  html_putf("<label>%s<textarea name=\"text\" rows=\"15\" cols=\"79\" "
            "wrap=\"soft\">\n", LNG("Text", "Text"));
  if (read_ && *read_)
    mbread(read_, 3);
  html_puts("</textarea></label>\n<div class=\"actions\">");
  html_putf("<button type=\"submit\">%s</button>",
            LNG("Senden", "Send"));
  html_putf("<button type=\"reset\" class=\"sec\">%s</button>",
            LNG("Zur&uuml;cksetzen", "Reset"));
  html_puts("</div>\n</form>\n");
}

/*---------------------------------------------------------------------------*/

void httpd::put_modern_createlogin (char *createlogin, char *createpw)
//*************************************************************************
//
//*************************************************************************
{
  html_putf("<h1>%s</h1>\n", LNG("Zugang anlegen", "Create account"));
  html_puts("<form class=\"form card\" method=\"post\" action=\"/askok\">\n");
  if (modern_de())
    html_putf("<p>Rufzeichen eingeben und ein Passwort (max. 8 Zeichen) "
              "w&auml;hlen. Das geht nur, wenn f&uuml;r dein Rufzeichen noch "
              "kein Passwort gesetzt ist. Sonst bitte an den Sysop (%s) "
              "schreiben.</p>\n", m.sysopcall);
  else
    html_putf("<p>Enter your callsign and choose a password (max. 8 "
              "characters). This only works if no password is set for your "
              "callsign yet; otherwise write to the sysop (%s).</p>\n",
              m.sysopcall);
  html_putf("<label>%s<input type=\"text\" name=\"createlogin\" "
            "autocapitalize=\"characters\" maxlength=\"9\" required value=\"",
            LNG("Rufzeichen", "Callsign"));
  html_putesc(createlogin);
  html_puts("\"></label>\n");
  html_putf("<label>%s<input type=\"password\" name=\"createpw\" "
            "autocomplete=\"new-password\" maxlength=\"8\" required value=\"",
            LNG("Passwort", "Password"));
  html_putesc(createpw);
  html_puts("\"></label>\n<div class=\"actions\">");
  html_putf("<button type=\"submit\">%s</button></div>\n</form>\n",
            LNG("Anlegen", "Create"));
}

/*---------------------------------------------------------------------------*/

static void base64enc (const char *in, char *out, int maxlen)
//*************************************************************************
//
// Base64-Kodierung (fuer das Anmelde-Cookie)
//
//*************************************************************************
{
  static const char tab[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  int len = strlen(in);
  int i, o = 0;
  unsigned v;

  for (i = 0; i < len && o + 5 < maxlen; i += 3)
  {
    v = ((unsigned char) in[i]) << 16;
    if (i + 1 < len) v |= ((unsigned char) in[i + 1]) << 8;
    if (i + 2 < len) v |= ((unsigned char) in[i + 2]);
    out[o++] = tab[(v >> 18) & 63];
    out[o++] = tab[(v >> 12) & 63];
    out[o++] = (i + 1 < len) ? tab[(v >> 6) & 63] : '=';
    out[o++] = (i + 2 < len) ? tab[v & 63] : '=';
  }
  out[o] = 0;
}

/*---------------------------------------------------------------------------*/

void httpd::put_login_redirect (void)
//*************************************************************************
//
// Nach erfolgreicher Formular-Anmeldung: Cookie setzen, zur Startseite
//
//*************************************************************************
{
  char lp[CALLEN + NAMELEN + 3];

  snprintf(lp, sizeof(lp), "%s:%s", login, pw);
  base64enc(lp, userpass, sizeof(userpass));
  html_putf("HTTP/1.0 303 See Other\n");
  html_putf("Date: %s\n", ht_time(ad_time()));
  html_putf("Server: " STD_BOXHEADER "/" VNUMMER "\n");
  html_putf("Set-Cookie: %s=%s; path=/; expires=%s; HttpOnly; SameSite=Lax\n",
            m.boxname, userpass, ht_time(ad_time() + MAXAGE));
  html_putf("Location: /\nContent-type: text/html\n\n");
  html_putf("<a href=\"/\">%s</a>\n", m.boxname);
}

/*---------------------------------------------------------------------------*/

void httpd::put_modern_loginform (void)
//*************************************************************************
//
//*************************************************************************
{
  char guestpw_[NAMELEN+5];

  html_puts("<form method=\"post\" action=\"/mlogin\">\n"
            "<label>Rufzeichen / Callsign<input name=\"lcall\" "
            "autocomplete=\"username\" autocapitalize=\"characters\" "
            "autocorrect=\"off\" spellcheck=\"false\" enterkeyhint=\"next\" "
            "maxlength=\"9\" required></label>\n"
            "<label>Passwort / Password<input name=\"lpw\" type=\"password\" "
            "autocomplete=\"current-password\" autocapitalize=\"off\" "
            "autocorrect=\"off\" spellcheck=\"false\" enterkeyhint=\"go\" "
            "maxlength=\"20\" required>"
            "</label>\n<button type=\"submit\">Anmelden / Log in</button>\n"
            "</form>\n");
#ifdef _GUEST
  // Gastzugang per Schaltflaeche, das Gast-Passwort wird nie angezeigt
  if (strcmp(m.guestcall, "OFF"))
  {
    get_ttypw(m.guestcall, guestpw_);
    if (strlen(guestpw_) > 1)
      html_puts("<form method=\"post\" action=\"/mlogin\" class=\"guest\">"
                "<input type=\"hidden\" name=\"lguest\" value=\"1\">"
                "<button type=\"submit\" class=\"sec\">Als Gast lesen / "
                "Read as guest</button></form>\n");
    memset(guestpw_, 0, sizeof(guestpw_));
  }
#else
  (void) guestpw_;
#endif
}

/*---------------------------------------------------------------------------*/

static int webmenu_legal_url (const char *kw1, const char *kw2,
                              char *out, int max)
//*************************************************************************
//
// Sucht in http/webmenu.* (Menue der klassischen Ansicht) einen Link,
// dessen Text kw1 oder kw2 enthaelt, und liefert dessen Adresse.
// So werden bereits eingerichtete Impressum-/Datenschutz-Links
// automatisch auch in der modernen Ansicht verwendet.
//
//*************************************************************************
{
  static const char *files[] = { "http/webmenu.dl", "http/webmenu.gb", NULL };
  static char buf[4096];
  FILE *f;
  int i, n;
  char *a, *e, *h, *q, *t;

  for (i = 0; files[i]; i++)
  {
    f = s_fopen((char *) files[i], "lrt");
    if (! f) continue;
    n = fread(buf, 1, sizeof(buf) - 1, f);
    s_fclose(f);
    buf[n > 0 ? n : 0] = 0;
    for (a = buf; *a; a++)
      if (*a == '\r' || *a == '\n' || *a == '\t') *a = ' ';
    a = buf;
    while ((a = stristr(a, "<a ")) != NULL)
    {
      e = stristr(a, "</a>");
      if (! e) break;
      t = strchr(a, '>');
      h = stristr(a, "href=");
      if (t && t < e && h && h < t)
      {
        *e = 0;
        if (stristr(t, (char *) kw1) || stristr(t, (char *) kw2))
        {
          h += 5;
          if (*h == '"' || *h == '\'') h++;
          for (q = h; *q && *q != '"' && *q != '\'' && *q != ' '
                      && *q != '>'; q++);
          if (q - h > 0 && q - h < max)
          {
            memcpy(out, h, q - h);
            out[q - h] = 0;
            return 1;
          }
        }
        *e = '<';
      }
      a = e + 4;
    }
  }
  return 0;
}

static void legal_url (int privacy, char *out, int max)
//*************************************************************************
//
//*************************************************************************
{
  char *cfg = privacy ? m.httpprivacy : m.httpimprint;

  if (*cfg)
  {
    snprintf(out, max, "%s", cfg);
    return;
  }
  if (privacy ? webmenu_legal_url("datenschutz", "privacy", out, max)
              : webmenu_legal_url("impressum", "imprint", out, max))
    return;
  snprintf(out, max, "%s", privacy ? "/privacy.html" : "/imprint.html");
}

/*---------------------------------------------------------------------------*/

void httpd::put_modern_legal_links (void)
//*************************************************************************
//
// Impressum und Datenschutz, auf jeder Seite sichtbar
//
//*************************************************************************
{
  char url[200];

  legal_url(0, url, sizeof(url));
  html_puts("<nav class=\"legal\"><a href=\"");
  html_putesc(url);
  html_puts("\">Impressum / Imprint</a> &middot; <a href=\"");
  legal_url(1, url, sizeof(url));
  html_putesc(url);
  html_puts("\">Datenschutz / Privacy</a></nav>\n");
}

/*---------------------------------------------------------------------------*/

static void generate_legal_page (const char *fname, const char *title,
                                 const char **body)
//*************************************************************************
//
// Erzeugt eine Vorlage fuer Impressum/Datenschutz, falls nicht vorhanden.
// Der Sysop muss die Vorlage anpassen; sie wird nie ueberschrieben.
//
//*************************************************************************
{
  FILE *f;
  int i;

  if (http_file_exists(fname)) return;
  f = s_fopen((char *) fname, "sat");
  if (! f) return;
  fprintf(f, "<!DOCTYPE html>\n<html lang=\"de\"><head>"
             "<meta charset=\"iso-8859-1\">\n"
             "<meta name=\"viewport\" content=\"width=device-width, "
             "initial-scale=1\">\n<title>%s - %s</title>\n"
             "<link rel=\"stylesheet\" href=\"/modern.css\">\n"
             "</head><body class=\"modern\">\n"
             "<header class=\"bar\"><a class=\"brand\" href=\"/\"><b>%s</b>"
             "</a></header>\n<div class=\"layout\"><main class=\"card\">\n",
             m.boxname, title, m.boxname);
  for (i = 0; body[i]; i++)
    fprintf(f, body[i], m.boxname, m.sysopcall);
  fprintf(f, "<p><a href=\"/\">&larr; %s</a></p>\n</main></div>\n"
             "<footer class=\"foot\"><nav class=\"legal\">"
             "<a href=\"/imprint.html\">Impressum / Imprint</a> &middot; "
             "<a href=\"/privacy.html\">Datenschutz / Privacy</a></nav>"
             "</footer>\n</body></html>\n", m.boxname);
  s_fclose(f);
  trace(report, "generate_legal", "template %s created, please edit", fname);
}

/*---------------------------------------------------------------------------*/

void generate_legal_pages (void)
//*************************************************************************
//
//*************************************************************************
{
  // jede Zeile wird mit fprintf(boxname, sysopcall) ausgegeben
  static const char *imprint[] =
  {
    "<!-- VORLAGE: bitte vom Sysop ausfuellen (http/imprint.html) -->\n",
    "<h1>Impressum</h1>\n",
    "<p><b>Angaben gem&auml;&szlig; &sect; 5 DDG</b></p>\n",
    "<p>Vorname Name (Sysop %.0s%s)<br>Stra&szlig;e Hausnummer<br>"
    "PLZ Ort<br>Land</p>\n",
    "<p>E-Mail: name@example.org</p>\n",
    "<p>Packet Radio Mailbox %s, betrieben als Amateurfunkstelle "
    "(nicht kommerziell). Sysop: %s</p>\n",
    "<h2>Imprint</h2>\n<p>Responsible for this mailbox: see above.</p>\n",
    NULL
  };
  static const char *privacy[] =
  {
    "<!-- VORLAGE: bitte vom Sysop pruefen und ergaenzen "
    "(http/privacy.html) -->\n",
    "<h1>Datenschutzerkl&auml;rung</h1>\n",
    "<h2>Verantwortlicher</h2>\n<p>Siehe <a href=\"/imprint.html\">"
    "Impressum</a> (Mailbox %s, Sysop %s).</p>\n",
    "<h2>Welche Daten verarbeitet werden</h2>\n<ul>\n"
    "<li><b>Anmeldung:</b> Rufzeichen und Passwort, um den Zugang zu "
    "pr&uuml;fen.</li>\n",
    "<li><b>Protokolle:</b> Die Mailbox speichert Rufzeichen, Zeitpunkt "
    "und IP-Adresse von Anmeldungen in ihren Protokolldateien, um den "
    "Betrieb und die Sicherheit zu gew&auml;hrleisten "
    "(Art. 6 Abs. 1 lit. f DSGVO). Speicherdauer: [vom Sysop "
    "eintragen].</li>\n",
    "<li><b>Nachrichten:</b> Geschriebene Nachrichten werden in der "
    "Mailbox gespeichert und im Packet-Radio-Netz an andere Mailboxen "
    "weitergeleitet. Bulletins sind &ouml;ffentlich lesbar. Amateurfunk "
    "darf nicht verschl&uuml;sselt werden.</li>\n</ul>\n",
    "<h2>Cookies</h2>\n<p>Es wird nur ein technisch notwendiges "
    "Anmelde-Cookie gesetzt (&sect; 25 Abs. 2 TDDDG). Es gibt keine "
    "Tracking-, Statistik- oder Werbe-Cookies und keine Inhalte von "
    "Drittanbietern.</p>\n",
    "<h2>Deine Rechte</h2>\n<p>Du hast das Recht auf Auskunft, "
    "Berichtigung, L&ouml;schung, Einschr&auml;nkung der Verarbeitung, "
    "Widerspruch und Daten&uuml;bertragbarkeit sowie das Recht auf "
    "Beschwerde bei einer Datenschutz-Aufsichtsbeh&ouml;rde.</p>\n",
    "<h2>Privacy (English)</h2>\n<p>The mailbox processes callsign, "
    "password, login time and IP address for access control and "
    "security, stores messages and forwards them in the packet radio "
    "network. Only a strictly necessary login cookie is used.</p>\n",
    NULL
  };

  char url[200];

  legal_url(0, url, sizeof(url));
  if (! strcmp(url, "/imprint.html"))
    generate_legal_page("http/imprint.html", "Impressum", imprint);
  legal_url(1, url, sizeof(url));
  if (! strcmp(url, "/privacy.html"))
    generate_legal_page("http/privacy.html", "Datenschutz", privacy);
}

/*---------------------------------------------------------------------------*/

void httpd::put_frame (void)
//*************************************************************************
//
//*************************************************************************
{
  FILE *backfile = NULL;

  html_putf("<html><head>\n<meta http-equiv=\"expires\" content=\"0\"><title>%s - " LOGINSIGN "\n",
              m.boxname);
  html_putf("</title><frameset rows=\"150,*\">\n");
  html_putf("<frame scrolling=no src=\"/command\" name=\"cmd\">\n");
  html_putf("<frame scrolling=auto src=\"/login\" name=\"txt\">\n");
  html_putf("</frameset></head>\n");
  backfile = s_fopen("http/back.jpg", "srt");
  if (backfile)
  {
    s_fclose(backfile);
    html_putf("<noframe><body BGCOLOR=" BGCOL " background=\"/back.jpg\">\n");
  }
  else
    html_putf("<noframe><body BGCOLOR=" BGCOL ">\n");
  html_putf("<h1>Please use a browser with frame capability</h1><p>\n");
  put_homepage("");
  html_putf("</body></noframe>\n");
  html_putf("</html>\n");
}

/*---------------------------------------------------------------------------*/


//void httpd::postmsg (char *in, char *out, int outlen)
//*************************************************************************
//
//*************************************************************************
/*{
  int n = 0;
  char *pin = in;
  out[0] = 0;
  while (in[0])
  {
    out[1] = 0;
    if (n+2 > outlen)
    {
      trace(serious, "postmsg", "too short %s (%d)", pin, outlen);
      out[n]=0;
      return;
    }
    switch(in[0])
    {
      case '#':
      case '<':
      case '>':
      case '+':
      case '&':
      case '%':
      case '?':
      case '"':
      case 10:
      case 13:
         sprintf(out, "%%%02X", (unsigned) in[0]);
         out+=2;
         n+=2;
         break;
      default:
        if (in[0] == ' ')
          out[0] = '+';
        else
          out[0] = in[0];
    }
    out++;
    in++;
    n++;
  }
}*/

/*---------------------------------------------------------------------------*/

void httpd::start_http (char *name)
//*************************************************************************
//
//*************************************************************************
{
  char sign1[80];
  FILE *f;
  char cmd[200];
  char *head;
  char to[LINELEN+1];
  char life[LINELEN+1];
  char subj[LINELEN+1];
  char createlogin[LINELEN+1];
  char createpw[LINELEN+1];
  char *oldpw;
  char read_cmd[30];
  char read_[256];
  char tmpname[30];
  int a;
  unsigned int i;

  strcpy(sign1, "STARTHTTP");
  b->http = 1;
  httpsurface = 0;
  *cookie_login = *cookie_pw = 0; //oe3dzw, Initialisierung
  generate_css();
  generate_modern_css();
  get_request();
  if (status == 200 && formlogin)
  {
    put_login_redirect();
    return;
  }
  if (status == 200 && method != HEAD)
  {
    if (*file)
    {
      f = s_fopen(file, "lrb");
      put_header(NULL);
      if (f)
      {
        while ((a = fgetc(f)) != EOF) putv_sock(a);
        s_fclose(f);
      }
    }
    else
    {
      get_postarea("cmd=", cmd, 59);
      if (*cmd) head = cmd;
      else head = STD_BOXHEADER" V"VNUMMER;
      b->continous = 1;
      b->http = 2;
      if (httpsurface == 0)
      {
        if (! strcmp(uri, "/"))
        {
          put_header(NULL);
          put_frame();
          return;
        }
        else if (! stricmp(uri, "/command"))
        {
          put_header(head);
          put_homepage("");
          html_putf("</body></html>");
          return;
        }
      }
#ifdef DEBUG_HTTP
      trace(report, "httpd", "rx %d tx %d", b->rxbytes, b->txbytes);
#endif
      if (httpsurface == 0)
      {
        if (! stricmp(uri, "/login"))
        {
          put_header(head);
          html_putf("<pre>");
          mblogin(login, login_standard, "HTTP");
          html_putf("</pre>");
        }
      }
      else
      {
        if (stristr(uri, "/bread/") != uri)
        {
          put_header(head);
          if (httpsurface == 2)
          {
            html_putf("<h1>" LOGINSIGN "</h1>\n"
                      "<p><tt><b>Login: <FONT COLOR=\"#ff0000\">%s @ %s</FONT><FONT COLOR=\"#000000\"> [%s]</FONT></b></tt></p>\n",
                      login, m.boxadress, m.boxheader);
          }
          put_homepage("");
        }
        if (! strcmp(uri, "/"))
        {
          html_putf("<pre>");
          mblogin(login, login_standard, "HTTP");
          html_putf("</pre>");
        }
      }
      if ((! strcmp(uri, "/") && httpsurface != 0)
          || (! stricmp(uri, "/login") && httpsurface == 0))
      {}
      else if (! stricmp(uri, "/cmd"))
      {
        if (httpsurface == 0)
        put_header(head);
        if (IS_MODERN(httpsurface))
          html_putf("<input type=\"checkbox\" id=\"wrap\" class=\"wraptgl\" checked>"
                    "<label for=\"wrap\" class=\"wraplbl\">%s</label>\n",
                    modern_de() ? "Zeilen umbrechen" : "Wrap lines");
        html_putf("<pre class=\"textfeld\">");
        mblogin(login, login_silent, "HTTP");
        if (*sysopanswer && ! http_sysopcheck(sysopanswer))
          putf("Sysop: %s\n", LNG("Passwort falsch.", "wrong password."));
        else
          mailbef(cmd, 0);
        html_putf("</pre>");
      }
      else if (stristr(uri, "/bread/") == uri)
      {
        get_postarea("read=", read_, sizeof(read_));
        for (i = 0; i != strlen(read_); i++)
          read_[i] = (read_[i] == ':') ? '/' : read_[i];
        if      (stristr(uri + 7, ".jpg")) mimetype = JPG;
        else if (stristr(uri + 7, ".gif")) mimetype = GIF;
        else if (stristr(uri + 7, ".wav")) mimetype = WAV;
        else mimetype = BIN;
        //  mimetype = TXT;
        put_header(NULL);
        mblogin(login, login_silent, "HTTP");
        b->http = 1;
        mbread(read_, 4);
        return;
      }
      else if (! stricmp(uri, "/send"))
      {
        if (httpsurface == 0)
          put_header(head);
        mblogin(login, login_silent, "HTTP");
        get_postarea("to=", to, LINELEN);
        remove_emptyadd(to);
        get_postarea("life=", life, LINELEN);
        get_postarea("subj=", subj, LINELEN);
        get_postarea("read=", read_cmd, 29);
#ifdef _GUEST
        if (! strcmp(m.guestcall, login))
        {
          put_sendform(m.sysopcall, life, subj, read_cmd);
        }
        else
          put_sendform(to, life, subj, read_cmd);
#else
        put_sendform(to, life, subj, read_cmd);
#endif
        if (! *read_cmd)
        {
          get_postarea("era=", read_cmd, 29);
          if (*read_cmd) mbchange(read_cmd, w_erase, 0);
        }
      }
      else if (! stricmp(uri, "/ask"))
      {
        if (m.httpaccount)
        {
          if (httpsurface == 0)
            put_header(head);
          mblogin(login, login_silent, "HTTP");
          get_postarea("createlogin=", createlogin, LINELEN);
          get_postarea("createpw=", createpw, LINELEN);
          put_createlogin(createlogin, createpw);
        }
      }
      else if (! stricmp(uri, "/userlogin"))
      {
       if (m.httpguestfirst)
        {
         if (httpsurface == 0)
         {
           put_header(NULL);
           put_frame();
         }
         userlogin = 1;
         html_putf("<pre>");
         mblogin(login, login_standard, "HTTP");
         if (httpsurface == 0)
           html_putf("<meta http-equiv=\"refresh\" content=\"0\">");
         html_putf("</pre>");
        }
       }
#ifdef _GUEST
       else if (! stricmp(uri, "/guestlogin"))
       {
         if (httpsurface == 0)
         {
           put_header(NULL);
           put_frame();
         }
         guestlogin = 1;
         html_putf("<pre>");
         mblogin(login, login_standard, "HTTP");
         html_putf("</pre>");
/*  if (httpsurface == 0)
      put_header(head);
    html_putf("<pre>");
    html_putf("Not implemented yet\n");
    html_putf("</pre>");
*/
      }
#endif
      else if (! stricmp(uri, "/sendok"))
      {
        char *sendtext = (char *) t_malloc(contentlength + 1, "smsg");
 //     char *sendattach = (char *) t_malloc(contentlength + 1, "smsg");
        if (httpsurface == 0)
          put_header(head);
        html_putf("<pre>");
        mblogin(login, login_silent, "HTTP");
        get_postarea("text=", sendtext, contentlength, LINELEN-1);
#ifdef DEBUG_HTTP
        trace(report, "httpd", "debug: contentlength %ld len %ld",
                      contentlength, strlen(sendtext));
#endif
 //       get_postarea("attach=", sendattach, contentlength, LINELEN);
#ifdef _GUEST
        if (! strcmp(m.guestcall, login))
        {
          if (! m.httpshowsysopcall)
            get_postarea("to=", to, LINELEN);
          else
            strcpy(to, m.sysopcall);
        }
        else
          get_postarea("to=", to, LINELEN);
#else
        get_postarea("to=", to, LINELEN);
#endif
        get_postarea("life=", life, LINELEN);
        cut_blanktab(life);
        get_postarea("subj=", subj, LINELEN);
        if (m.ltquery > 0 && ! *life)
          html_putf("No, lifetime is missing!<BR>");
        else
        {
          sprintf(tmpname, "%s/%s.imp", TEMPPATH, time2filename(0));
          strlwr(tmpname);
          if ((f = s_fopen(tmpname, "swt")) != NULL)
          //oe3dzw: nnnn at start of line
          {
            s_fsetopt(f, 1);
            fprintf(f, "%s \nnnnn\nend\n", sendtext);
            s_fclose(f);
            t_free(sendtext);
#ifdef DEBUG_HTTP
            trace(report, "httpd", "debug: sysimport %s", to);
#endif
            sysimport(tmpname);
            if (*life)
              sprintf(cmd, "s %s #%s %s", to, life, subj);
            else
              sprintf(cmd, "s %s %s", to, subj);
            mailbef(cmd, 0);
#ifdef DEBUG_HTTP
            trace(report, "httpd", "debug: mail sent %s", to);
#endif
          }
          else putf(ms(m_filenotopen), strerror(errno));
          unlink(tmpname);
        }
        html_putf("</pre>");
      }
      else if (! stricmp(uri, "/askok"))
      {
        html_putf("<pre>");
        if (m.httpaccount)
        {
          if (httpsurface == 0)
            put_header(head);
          get_postarea("createlogin=", createlogin, LINELEN);
          get_postarea("createpw=", createpw, LINELEN);
          if (mbcallok(createlogin))
          {
            if (strlen(createpw) > 1)
            {
              mblogin(createlogin, login_silent, "HTTP");
              oldpw = get_ttypw(createlogin, "");
              if (! *oldpw)
              {
                if (strlen(createpw) < 9)
                {
                  if (put_ttypw(createlogin, createpw))
                  {
                    html_putf("<BR><P><B>Your account is created successful!</B><BR><P>\n");
                    html_putf("Don't forget the following data:<BR><P>\n");
                    html_putf("<B>Login:</B> %s</b><BR>\n", createlogin);
                    html_putf("<B>Password:</B> %s</b><BR>\n", createpw);
                  }
                  else
                    html_putf("<BR><P><B>Error occured!</B><BR><P>\n");
                }
                else
                  html_putf("<BR><B>Password too long!</B><P>Try again...\n");
              }
              else
              {
                html_putf("<BR><B>Account for %s has been already created!</B><BR>\n",
                     createlogin);
                html_putf("If you only want to change your password, write a mail to sysop (%s) by clicking \"send sysop\" <BR>\n",
                     m.sysopcall);
              }
            }
            else
              html_putf("<BR><B>Enter a password!</B><P>Try again...<BR>\n");
          }
          else
            html_putf("<BR><B>Invalid callsign:</B> %s <P>Try again...<BR>\n",
                      createlogin);
        }
        html_putf("</pre>");
      }
      else status = 404;
      if (status == 200)
      {
        if (httpsurface == 1)
          put_css_footer();
        if (IS_MODERN(httpsurface))
          put_modern_footer();
        html_putf("</body></html>");
      }
      else put_header(NULL);
    }
  }
  else put_header(NULL);
  if (strcmp(sign1, "STARTHTTP"))
    trace(fatal, "httpd", "sig starthttp broken");
}

/*---------------------------------------------------------------------------*/

void http_msghead (char *subj, char *from, char *to, time_t t)
//*************************************************************************
//
// Kopf einer Nachricht im Design "Klar"; oeffnet den einklappbaren
// Bereich fuer die technischen Kopfzeilen (wird in read.cpp geschlossen)
//
//*************************************************************************
{
  html_puts("<span class=\"mhead\"><b>");
  if (subj && *subj) html_putesc(subj);
  else html_puts("(-)");
  html_puts("</b><span>");
  html_puts(modern_de() ? "Von " : "From ");
  html_putesc(from);
  html_puts(modern_de() ? " an " : " to ");
  html_putesc(to);
  html_putf(" &middot; %s</span></span>", datestr(t, 10));
  html_putf("<details class=\"tech\" open><summary>%s</summary>",
            modern_de() ? "Technische Angaben" : "Technical details");
}

/*---------------------------------------------------------------------------*/

int http_rows (void)
//*************************************************************************
//
// 1, wenn Listen im Design "Klar" als Zeilen statt als Text kommen
//
//*************************************************************************
{
  return b->http == 2 && b->httprows;
}

/*---------------------------------------------------------------------------*/

void http_msgrow (char *board, unsigned long num, char *from, char *to,
                  time_t t, char *subj, int isnew, int link)
//*************************************************************************
//
// Eine Nachricht in einer Liste (Design "Klar"): Rufzeichen des Absenders,
// Rubrik, Titel, Datum
//
//*************************************************************************
{
  if (link)
    html_putf("<a class=\"msg%s\" href=\"/cmd?cmd=READ+%s+%lu\">",
              isnew ? " new" : "", board, num);
  else
    html_putf("<span class=\"msg%s\">", isnew ? " new" : "");
  // links das Rufzeichen des Absenders (blau hinterlegt), dann die Rubrik,
  // dann der Titel, rechts das Datum
  html_puts("<em>");
  if (from && *from) html_putesc(from);
  else html_puts("-");
  html_puts("</em>");
  if (to && *to)
  {
    html_puts("<i>");
    html_putesc(to);
    html_puts("</i>");
  }
  html_puts("<b>");
  if (subj && *subj) html_putesc(subj);
  else html_puts("(-)");
  html_puts("</b>");
  html_putf("<span>%s</span>", datestr(t, 1));
  html_puts(link ? "</a>" : "</span>");
}

/*---------------------------------------------------------------------------*/

void html_putf (char *format, ...)
//*************************************************************************
//
// Gibt Zeichen als HTML-Code aus
//
//*************************************************************************
{
  va_list argpoint;
  char cbuf[260];
  char *s = cbuf;
  int ht = b->http;

  if (! ht) return;
  va_start(argpoint, format);
#ifdef __LINUX__
  int ret = vsnprintf(cbuf, sizeof(cbuf), format, argpoint);
#else
  int ret = _vsnprintf(cbuf, sizeof(cbuf) - 1, format, argpoint);
#endif
  va_end(argpoint);

  if ((m.tcpiptrace == 1) || (m.tcpiptrace == 8)) httplog("TX", s);
  if (ret == -1)
  {
    s[50] = 0;
    trace(fatal, "html_putf", "long %s", s);
  }
  b->http = 1;
  while (*s) putv(*(s++));
  b->http = ht;
}

/*---------------------------------------------------------------------------*/

void mblogin_http (char *name)
//*************************************************************************
//
//*************************************************************************
{
  httpd ht;
//oe3dzw
  strcpy(b->uplink, "HTTP");
  strcpy(b->peerip, name);
  *b->logincall = 0;
//  b->httpd = (void*) &ht;
  ht.start_http(name);
  putflush_sock();
  disconnect_sock();
}

/*---------------------------------------------------------------------------*/

/*---------------------------------------------------------------------------*/

// Sysop-Anmeldung per HTTP. Jede Webanfrage ist eine eigene Anmeldung,
// daher zweistufig: SYSOP, MD2 oder MD5 per /cmd liefert die Abfrage wie am
// Terminal ("BOX> ..."), die Box merkt sich die erwartete Antwort fuer das
// Rufzeichen (2 Minuten, nur einmal). Die naechste Anfrage bringt die
// Antwort in der Kopfzeile "X-BCM-Sysop: <antwort>" und laeuft dann mit
// Sysop-Rechten. Passwoerter wie bisher aus passwd.bcm (Zeile 1/2/3).

#define HTTPSYSOP_SLOTS 8
#define HTTPSYSOP_TIME  120

static struct
{
  char call[CALLEN+1];
  char result[40];
  char type;
  char pwfound;
  time_t time;
} httpsysop[HTTPSYSOP_SLOTS];

/*---------------------------------------------------------------------------*/

static void http_sysoppw (char type, char *pw, int len)
//*************************************************************************
//
//  Sysop-Passwort aus passwd.bcm: Zeile 1 BayCom, 2 MD2, 3 MD5
//
//*************************************************************************
{
  FILE *f;
  int line = type == 0 ? 1 : (type == 2 ? 2 : 3);
  *pw = 0;
  if ((f = s_fopen(PASSWDNAME, "srt")) != NULL)
  {
    for (int i = 0; i < line; i++)
      if (! fgets(pw, len - 1, f)) { *pw = 0; break; }
    s_fclose(f);
  }
  rm_crlf(pw);
  if (strlen(pw) > 80) pw[80] = 0;
}

/*---------------------------------------------------------------------------*/

void http_sysopchallenge (char type)
//*************************************************************************
//
//  Gibt die Abfrage aus und merkt sich die erwartete Antwort
//
//*************************************************************************
{
  char pw[BUFLEN];
  char request[40];
  int i, slot = 0;

  http_sysoppw(type, pw, sizeof(pw));
  int pwfound = !! *pw;
  if (! pwfound) strcpy(pw, datestr(ad_time(), 11)); // Attrappe
  for (i = 0; i < HTTPSYSOP_SLOTS; i++)
  {
    if (! strcmp(httpsysop[i].call, b->logincall)) { slot = i; break; }
    if (httpsysop[i].time < httpsysop[slot].time) slot = i;
  }
  if (type == 0)
    genPWstring(pw, request, httpsysop[slot].result);
#ifdef FEATURE_MDPW
  else
    genMDstring(type, pw, request, httpsysop[slot].result);
#endif
  safe_strcpy(httpsysop[slot].call, b->logincall);
  httpsysop[slot].type = type;
  httpsysop[slot].pwfound = pwfound;
  httpsysop[slot].time = ad_time();
  putf("%s> %s\n", m.boxname, request);
}

/*---------------------------------------------------------------------------*/

int http_sysopcheck (char *answer)
//*************************************************************************
//
//  Prueft die Antwort aus X-BCM-Sysop; bei Erfolg Sysop-Rechte fuer
//  diese Anfrage. Jede Abfrage gilt nur einmal.
//
//*************************************************************************
{
  int ok = 0;
  for (int i = 0; i < HTTPSYSOP_SLOTS; i++)
  {
    if (strcmp(httpsysop[i].call, b->logincall) || ! *httpsysop[i].call)
      continue;
    if (   httpsysop[i].pwfound && *httpsysop[i].result
        && ad_time() - httpsysop[i].time <= HTTPSYSOP_TIME)
    {
      if (httpsysop[i].type == 0)
        ok = strlen(answer) < 40 && !! strstr(answer, httpsysop[i].result);
      else
        ok = ! stricmp(answer, httpsysop[i].result);
    }
    memset(&httpsysop[i], 0, sizeof(httpsysop[i]));
  }
  if (ok)
  {
    b->sysop = 1;
    cmdlog("*** HTTP sysop ok");
    pwlog(b->logincall, b->uplink, "sysop ok");
  }
  else
  {
    cmdlog("*** HTTP sysop FAILURE ***");
    pwlog(b->logincall, b->uplink, "sysop failure");
  }
  return ok;
}
