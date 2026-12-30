package cn.lokmir.doucun;

import java.net.URI;
import java.util.*;
import java.util.regex.*;
import org.json.*;

final class Parser {
    // Only full-size keys validated by VideoProbe, never a styled H5 URL.
    static boolean originalPhoto(String url){
        return url!=null&&url.matches("https://sns-img-q[cn]\\.xhscdn\\.com/(?:[a-zA-Z0-9_-]{1,64}/){0,3}[a-zA-Z0-9_-]{16,128}");
    }
    static boolean refreshPoster(boolean hasOriginal,boolean frame,String edition){
        return hasOriginal ? !"live-original".equals(edition) : !frame&&!"live-original".equals(edition);
    }
    static final Pattern URL = Pattern.compile("https?://[^\\s<>\"'，。；！、（）【】]+", Pattern.CASE_INSENSITIVE);
    static final Pattern WORK = Pattern.compile("(?:/(?:video|note|slides)/|[?&]modal_id=)(\\d{10,})");
    static boolean xhs(String raw) {
        URI uri=https(raw);
        if(uri==null)return false;
        String host=uri.getHost().toLowerCase(Locale.ROOT);
        if(host.equals("xhslink.com"))return uri.getRawPath().matches("/(?:[ao]/)?[a-zA-Z0-9_-]{1,128}/?");
        return (host.equals("www.xiaohongshu.com")||host.equals("xiaohongshu.com"))
            &&uri.getRawPath().matches("/(?:discovery/item|explore)/[a-f0-9]{24}/?");
    }
    static String work(String url) {
        if(xhs(url)){
            URI uri=URI.create(url);
            if(uri.getHost().equalsIgnoreCase("xhslink.com"))return "";
            String[] parts=uri.getRawPath().split("/");
            return "xhs-"+parts[parts.length-1];
        }
        Matcher m=WORK.matcher(url);
        return m.find()?m.group(1):"";
    }
    private static URI https(String raw) {
        try {
            if(raw.length()>16384 || raw.contains("\\")) return null;
            URI uri=new URI(raw);
            if(!"https".equalsIgnoreCase(uri.getScheme()) || uri.getHost()==null || uri.getRawUserInfo()!=null ||
                (uri.getPort()!=-1 && uri.getPort()!=443)) return null;
            return uri;
        } catch(Exception invalid){return null;}
    }
    static boolean allowed(String raw,boolean media) {
        URI uri=https(raw);
        if(uri==null)return false;
        String host=uri.getHost().toLowerCase(Locale.ROOT);
        if(media&&host.endsWith(".xhscdn.com"))return true;
        if(media&&uri.getPath().toLowerCase(Locale.ROOT).contains("/aweme-client-static-resource/"))return false;
        if(!media&&xhs(raw))return true;
        String domains="douyin.com iesdouyin.com";
        if(media) domains+=" douyinvod.com bytecdn.com ibytedtos.com ixigua.com snssdk.com amemv.com pstatp.com toutiaovod.com volccdn.com bytedance.com zcidclink.com 365yg.com douyinpic.com douyincdn.com byteimg.com";
        for(String d:domains.split(" ")) if(host.equals(d)||host.endsWith("."+d))return true;
        return false;
    }
    // Rebuild the diagnostic link from public identifiers only.
    static String logLink(String raw){
        if(!allowed(raw,false)||xhs(raw))return "";
        URI uri=URI.create(raw);
        String path=uri.getRawPath();
        if("v.douyin.com".equalsIgnoreCase(uri.getHost())&&path.matches("/[A-Za-z0-9_-]{1,128}/?"))
            return "https://v.douyin.com"+path;
        Matcher match=Pattern.compile("/(?:share/)?(note|video|slides)/([0-9]{10,32})/?").matcher(path);
        boolean identified=match.matches();
        String id=identified?match.group(2):"",kind=identified?match.group(1):"video";
        if(uri.getRawQuery()!=null)for(String query:uri.getRawQuery().split("&")){
            if(!query.startsWith("modal_id="))continue;
            String modal=query.substring(9);
            if(!modal.matches("[0-9]{10,32}")||!id.isEmpty()&&!id.equals(modal))return "";
            id=modal;
        }
        return id.isEmpty()?"":"https://www.douyin.com/"+kind+"/"+id;
    }
    private static final String DELIVERY="down-updatekh18.hbtl.cn";
    // A delivery hop, never an initial URL. Require the indexed load balancer
    // and a single opaque video node below it, not an arbitrary sibling.
    private static final Pattern VOD_EDGE=Pattern.compile("v[a-z0-9]{20,62}\\.free-lbv[0-9]{1,2}\\.idouyinvod\\.com");
    private static boolean edge(URI uri){
        return uri!=null&&uri.getHost()!=null&&VOD_EDGE.matcher(uri.getHost().toLowerCase(Locale.ROOT)).matches();
    }
    // Delivery nodes are never initial media URLs.
    private static boolean redirectEndpoint(String raw,boolean video){
        if(allowed(raw,true))return true;
        if(!video)return false;
        URI uri=https(raw);
        if(uri==null)return false;
        String host=uri.getHost().toLowerCase(Locale.ROOT);
        if(edge(uri))return uri.getRawPath().length()>1&&!watermarked(uri)&&uri.getRawFragment()==null;
        if(host.equals(DELIVERY))return uri.getRawPath().length()>1;
        if(!host.endsWith(".vegslb.com")&&!host.endsWith(".bdcgslb.com"))return false;
        try{
            URI asset=URI.create("https:/"+uri.getRawPath());
            String origin=asset.getHost();
            if(origin==null||!origin.equals(asset.getRawAuthority())||
                !origin.toLowerCase(Locale.ROOT).endsWith(".douyinvod.com")||
                asset.getRawPath().length()<2||watermarked(asset))return false;
            if(uri.getRawQuery()==null)return true;
            boolean seen=false;
            for(String pair:uri.getRawQuery().split("&")){
                int eq=pair.indexOf('=');
                String key=java.net.URLDecoder.decode(eq<0?pair:pair.substring(0,eq),"UTF-8");
                if(!"real_host".equals(key))continue;
                if(seen||eq<0)return false;
                seen=true;
                String value=java.net.URLDecoder.decode(pair.substring(eq+1),"UTF-8");
                if(!origin.equalsIgnoreCase(value) &&
                    !origin.equalsIgnoreCase(new String(Base64.getDecoder().decode(value),"US-ASCII")))return false;
            }
            return true;
        }catch(Exception invalid){return false;}
    }
    // Resolve a Location without ever sending a cleartext request.
    static String redirect(String source,String location,boolean video,boolean upgraded){
        if(!redirectEndpoint(source,video)||location==null||location.trim().isEmpty())return null;
        try{
            String next=new java.net.URL(new java.net.URL(source),location).toString();
            URI target=new URI(next);
            if("http".equalsIgnoreCase(target.getScheme())){
                if(!video||upgraded||target.getRawUserInfo()!=null||target.getHost()==null||
                   (target.getPort()!=-1&&target.getPort()!=80))return null;
                next="https://"+target.getHost()+target.getRawPath()+
                    (target.getRawQuery()==null?"":"?"+target.getRawQuery());
            }
            if(!redirectEndpoint(next,video)||next.equals(source)||video&&watermarked(target))return null;
            if((edge(target)||DELIVERY.equalsIgnoreCase(target.getHost()))&&
                (!"https".equalsIgnoreCase(target.getScheme())||
                 !URI.create(source).getHost().toLowerCase(Locale.ROOT).endsWith(".douyinvod.com")))return null;
            return next;
        }catch(Exception bad){return null;}
    }
    // Only absolute Unix timestamps are meaningful here. Never reconstruct a signed URL.
    static long expiration(String raw){
        String query=URI.create(raw).getRawQuery();
        if(query==null)return Long.MAX_VALUE;
        long found=Long.MAX_VALUE;
        for(String field:query.split("&")){
            int eq=field.indexOf('=');
            if(eq<0)continue;
            String key=field.substring(0,eq).toLowerCase(Locale.ROOT);
            if(!key.equals("x-expires")&&!key.equals("expires"))continue;
            String value=field.substring(eq+1);
            if(found!=Long.MAX_VALUE||!value.matches("[1-9][0-9]{9}([0-9]{3})?"))return Long.MAX_VALUE;
            found=Long.parseLong(value)/(value.length()==13?1000:1);
        }
        return found;
    }
    static JSONArray current(JSONArray urls,long now)throws JSONException{
        JSONArray valid=new JSONArray(),soon=new JSONArray();
        for(int i=0;i<urls.length();i++){
            String raw=urls.getString(i);
            long end=expiration(raw);
            if(end>now)(end-now<=60?soon:valid).put(raw);
        }
        for(int i=0;i<soon.length();i++)valid.put(soon.getString(i));
        return valid;
    }
    static JSONArray untried(JSONObject task)throws JSONException{
        Set<String> seen=new HashSet<>();
        JSONArray attempted=task.optJSONArray("attempted"),result=new JSONArray();
        if(attempted==null)return result;
        for(int i=0;i<attempted.length();i++)seen.add(attempted.getString(i));
        JSONArray valid=current(videoURLs(task.getJSONArray("urls")),System.currentTimeMillis()/1000);
        for(int i=0;i<valid.length();i++)if(!seen.contains(valid.getString(i)))result.put(valid.getString(i));
        return result;
    }
    // Input is the ordered, validated and deduplicated playback list.
    static final int MAX_ATTEMPTS=6;
    static JSONArray attempts(JSONArray urls,int used)throws JSONException{
        JSONArray plan=new JSONArray();
        for(int i=0;urls.length()>0&&i<MAX_ATTEMPTS-used;i++)plan.put(urls.getString(i%urls.length()));
        return plan;
    }
    static String alternateLine(String raw,int line){
        URI uri=https(raw);
        if(line<1||line>2||uri==null||uri.getRawFragment()!=null||!raw.equals(playback(uri)))return null;
        String[] fields=uri.getRawQuery().split("&",-1);
        Set<String> keys=new HashSet<>();
        int selector=-1;
        for(int i=0;i<fields.length;i++){
            String field=fields[i];
            if(!field.matches("(video_id|line|ratio|logo_name)=[a-zA-Z0-9_-]{1,128}")||
               !keys.add(field.substring(0,field.indexOf('='))))return null;
            if(field.equals("line=0"))selector=i;
        }
        if(selector<0)return null;
        fields[selector]="line="+line;
        return raw.substring(0,raw.indexOf('?')+1)+String.join("&",fields);
    }
    static JSONArray routes(JSONArray urls,int used)throws JSONException{
        if(urls.length()==0)return new JSONArray();
        String first=urls.getString(0);
        JSONArray choices=new JSONArray().put(first);
        // Use a distinct, already validated mirror before spending the entire budget on one endpoint.
        if(alternateLine(first,1)!=null){
            for(int i=1;i<urls.length();i++){
                String mirror=urls.getString(i);
                if(allowed(mirror,true)&&!https(first).getHost().equalsIgnoreCase(https(mirror).getHost())){
                    choices.put(mirror);break;
                }
            }
        }
        for(int n=1;n<=2;n++){
            String next=alternateLine(first,n);
            if(next!=null)choices.put(next);
        }
        if(choices.length()==1)return attempts(urls,used);
        return attempts(choices,used);
    }
    static JSONArray remainingRoutes(JSONObject task)throws JSONException{
        JSONArray mirrors=untried(task);
        if(mirrors.length()>0)return mirrors;
        // Only the original validated entries can be replayed. Never reuse a rejected Location.
        return current(videoURLs(task.getJSONArray("urls")),System.currentTimeMillis()/1000);
    }
    static String inspectionPage(String current){
        if(!allowed(current,false))return null;
        String canonical=logLink(current);
        if(canonical.isEmpty()||work(canonical).isEmpty()||canonical.contains("/slides/"))return current;
        if(!canonical.equals(current))return canonical;
        return canonical.replace("https://www.douyin.com/","https://m.douyin.com/share/")+"/";
    }
    static JSONArray renewedVideo(String work,String page,JSONArray old,JSONArray fresh)throws JSONException{
        JSONArray result=new JSONArray();
        if(work.isEmpty()||!allowed(page,false)||!work.equals(work(page))||old.length()!=1||fresh.length()!=1)return result;
        JSONObject before=old.getJSONObject(0),next=fresh.getJSONObject(0);
        if(!before.optBoolean("standalone")||before.optBoolean("renewed")||!next.optBoolean("standalone"))return result;
        Set<String> seen=new HashSet<>();
        JSONArray tried=before.getJSONArray("urls"),urls=current(videoURLs(next.getJSONArray("urls")),System.currentTimeMillis()/1000),unused=new JSONArray();
        for(int i=0;i<tried.length();i++)seen.add(tried.getString(i));
        for(int i=0;i<urls.length();i++)if(seen.add(urls.getString(i)))unused.put(urls.getString(i));
        // The same official playback entry can issue a fresh signed CDN route.
        // Only retry a re-confirmed entry, never an unchanged direct media URL.
        if(unused.length()==0)for(int i=0;i<urls.length();i++){
            String raw=urls.getString(i);
            URI uri=URI.create(raw);
            if(("/aweme/v1/play/".equals(uri.getRawPath())||"/aweme/v1/play".equals(uri.getRawPath()))
                    &&raw.equals(playback(uri))){
                unused.put(raw);break;
            }
        }
        // Keep untried mirrors after fresh signatures. A stale snapshot alone
        // must not short-circuit the WebView refresh.
        if(unused.length()>0){
            JSONArray mirrors=untried(before);
            for(int i=0;i<mirrors.length();i++)unused.put(mirrors.getString(i));
        }
        if(unused.length()>0)result.put(item("1v",true,unused).put("standalone",true).put("renewed",true));
        return result;
    }
    static String link(String text){
        if(text==null || text.length()>65536)return null;
        Matcher m=URL.matcher(text);
        String result=null;
        while(m.find()){
            String url=m.group().replaceFirst("(?i)^http:","https:").replaceFirst("[.,!;)]+$","");
            if(!allowed(url,false))continue;
            if(result!=null&&!result.equals(url))return null;
            result=url;
        }
        return result;
    }
    static void append(JSONArray list,JSONArray src) {
        if(src==null)return;
        for(int i=0;i<src.length() && list.length()<12;i++)
            if(allowed(src.optString(i),true))list.put(src.optString(i));
    }
    static boolean watermarked(URI uri) {
        return "/aweme/v1/playwm".equalsIgnoreCase(uri.getPath())
            || "/aweme/v1/playwm/".equalsIgnoreCase(uri.getPath());
    }
    // Mirror iOS VideoDownloadPolicy. Never change a signed query or guess a different ID.
    private static String playback(URI uri) {
        if(!"aweme.snssdk.com".equalsIgnoreCase(uri.getHost()) || uri.getRawQuery()==null)return null;
        String id=null;
        try {
            for(String pair:uri.getRawQuery().split("&")){
                int eq=pair.indexOf('=');
                String key=java.net.URLDecoder.decode(eq<0?pair:pair.substring(0,eq),"UTF-8");
                if(!"video_id".equals(key))continue;
                if(id!=null || eq<0)return null;
                id=java.net.URLDecoder.decode(pair.substring(eq+1),"UTF-8");
                if(!id.matches("[a-zA-Z0-9_-]{1,128}"))return null;
            }
        }catch(Exception invalid){return null;}
        if(id==null)return null;
        String result="https://"+uri.getRawAuthority()+"/aweme/v1/play"
            +(uri.getPath().endsWith("/")?"/":"")+"?"+uri.getRawQuery();
        return allowed(result,true)?result:null;
    }
    static JSONArray videoURLs(JSONArray input){
        Set<String> normal=new LinkedHashSet<>(),fallback=new LinkedHashSet<>();
        for(int i=0;i<input.length();i++){
            String raw=input.optString(i);
            if(!allowed(raw,true))continue;
            URI uri=URI.create(raw);
            if(!watermarked(uri))normal.add(raw);
            else {
                String equivalent=playback(uri);
                if(equivalent!=null)fallback.add(equivalent);
            }
        }
        normal.addAll(fallback);
        JSONArray result=new JSONArray();
        for(String raw:normal){
            if(result.length()==12)break;
            result.put(raw);
        }
        return result;
    }
    static JSONObject item(String id,boolean video,JSONArray urls)throws JSONException{
        return new JSONObject().put("id",id).put("video",video).put("urls",video?videoURLs(urls):urls);
    }
    // The matching public-page snapshot can retain a clip missing from the final WebView response.
    static void supplementMotion(JSONObject result,JSONObject snapshot)throws JSONException{
        if(snapshot==null||!result.optBoolean("hasStructuredImages")||!snapshot.optBoolean("hasStructuredImages"))return;
        String id=work(result.optString("page"));
        if(id.isEmpty()||!id.equals(work(snapshot.optString("page"))))return;
        JSONArray current=result.getJSONArray("candidates"),prior=snapshot.getJSONArray("candidates");
        for(int i=0;i<current.length();i++){
            JSONObject image=current.getJSONObject(i);
            if(!"image".equals(image.optString("kind"))||image.optInt("imageIndex")<=0)continue;
            URI url=https(image.optString("url"));
            if(url==null||!allowed(url.toString(),true))continue;
            String stem=url.getRawPath().split("~",2)[0];
            if(stem.length()<12)continue;
            JSONObject match=null;
            for(int j=0;j<prior.length();j++){
                JSONObject other=prior.getJSONObject(j);
                if(!"image".equals(other.optString("kind"))||image.optInt("imageIndex")!=other.optInt("imageIndex"))continue;
                URI previous=https(other.optString("url"));
                if(previous==null||!allowed(previous.toString(),true)||!stem.equals(previous.getRawPath().split("~",2)[0]))continue;
                if(match!=null){match=null;break;}
                match=other;
            }
            if(match==null||match.optJSONArray("pairedVideoURLs")==null)continue;
            JSONArray clips=new JSONArray();
            append(clips,image.optJSONArray("pairedVideoURLs"));
            append(clips,match.optJSONArray("pairedVideoURLs"));
            image.put("pairedVideoURLs",videoURLs(clips));
        }
    }
    static JSONArray plan(JSONObject result,boolean motion)throws JSONException{
        JSONArray entries=result.getJSONArray("candidates"),tasks=new JSONArray(),single=new JSONArray();
        boolean album=result.optBoolean("hasStructuredAlbum"),discardedLabel=false;
        for(int i=0;i<Math.min(60,entries.length());i++){
            JSONObject c=entries.getJSONObject(i);
            boolean video=c.optString("kind").equals("video");
            int slot=c.optInt(video?"albumIndex":"imageIndex",0);
            JSONArray urls=new JSONArray();
            append(urls,new JSONArray().put(c.optString("url")));
            append(urls,c.optJSONArray("alternativeURLs"));
            if(!video&&urls.length()==0&&c.optString("url").toLowerCase(Locale.ROOT).contains("/aweme-client-static-resource/")){
                discardedLabel=true;
                continue;
            }
            if(slot==0 && video){
                for(int j=0;j<urls.length();j++)single.put(urls.optString(j));
                continue;
            }
            if(slot<1||slot>50)continue;
            album=true;
            tasks.put(item(slot+(video?"v":"p"),video,urls));
            JSONArray clips=new JSONArray();
            append(clips,c.optJSONArray("pairedVideoURLs"));
            if(!video && motion && clips.length()>0)tasks.put(item(slot+"m",true,clips));
        }
        if((!album||discardedLabel&&tasks.length()==0) && single.length()>0)tasks.put(item("1v",true,single).put("standalone",true));
        return tasks;
    }
}
