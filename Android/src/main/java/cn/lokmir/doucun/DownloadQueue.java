package cn.lokmir.doucun;

import java.util.*;
import org.json.JSONArray;

/** Main-thread queue of validated work pages. Media URLs stay in the active transfer checkpoint. */
final class DownloadQueue {
    private final Store db;
    private final List<String> waiting=new ArrayList<>(),failed=new ArrayList<>();
    private String resolving;
    private final Set<String> manualPages=new HashSet<>();
    boolean manual(){return manualPages.contains(identity(resolving));}

    DownloadQueue(Store store){
        db=store;
        manualPages.addAll(db.p.getStringSet("manualPages",Collections.emptySet()));
        resolving="";
        // A process can stop between claiming the page and creating its transfer.
        if(!db.p.contains("todo"))add(db.p.getString("resolvingPage",""));
        for(String key:new String[]{"downloadPages","retryPages"}){
            JSONArray pages=db.array(key);
            for(int i=0;i<pages.length();i++){
                String page=pages.optString(i);
                if(!Parser.allowed(page,false)||contains(waiting,page)||contains(failed,page))continue;
                (key.equals("downloadPages")?waiting:failed).add(page);
            }
        }
        persist();
    }
    static String identity(String page){
        if(page==null||page.isEmpty())return "";
        String work=Parser.work(page);
        if(!work.isEmpty())return "work:"+work;
        String clean=Parser.logLink(page);
        return clean.isEmpty()?page:clean.replaceFirst("/$","");
    }
    private static boolean contains(List<String> links,String page){
        String key=identity(page);
        for(String link:links)if(identity(link).equals(key))return true;
        return false;
    }
    private boolean add(String page){
        if(page==null||!Parser.allowed(page,false)||contains(waiting,page))return false;
        String clean=Parser.logLink(page);
        waiting.add(clean.isEmpty()?page:clean);
        return true;
    }
    boolean offer(String page,String active){return offer(page,active,false);}
    boolean offer(String page,String active,boolean manual){
        if(page==null||!Parser.allowed(page,false))return false;
        String key=identity(page);
        if(key.equals(identity(active))||key.equals(identity(resolving))||
            key.equals(identity(db.p.getString("original","")))||key.equals(identity(db.p.getString("source",""))))return false;
        if(!add(page))return false;
        if(manual)manualPages.add(key);else manualPages.remove(key);
        failed.removeIf(link->key.equals(identity(link)));
        persist();return true;
    }
    String claim(){
        if(waiting.isEmpty()||!resolving.isEmpty())return null;
        resolving=waiting.remove(0);
        persist();return resolving;
    }
    void finish(String page,boolean error){
        if(!resolving.isEmpty())page=resolving;
        resolving="";
        if(page!=null&&Parser.allowed(page,false)){
            String key=identity(page);
            failed.removeIf(link->key.equals(identity(link)));
            if(error&&!contains(waiting,page)){
                String clean=Parser.logLink(page);
                failed.add(clean.isEmpty()?page:clean);
            }
        }
        persist();
    }
    void remove(String page){waiting.remove(page);failed.remove(page);persist();}
    int count(){return waiting.size();}
    List<String> pending(){return new ArrayList<>(waiting);}
    List<String> errors(){return new ArrayList<>(failed);}
    void clearWaiting(){waiting.clear();persist();}
    void retryAll(){
        for(String page:failed)add(page);
        failed.clear();persist();
    }
    private void persist(){
        if(!manualPages.isEmpty()){
            Set<String> live=new HashSet<>();
            for(String page:waiting)live.add(identity(page));
            for(String page:failed)live.add(identity(page));
            live.add(identity(resolving));
            manualPages.retainAll(live);
        }
        db.p.edit().putStringSet("manualPages",new HashSet<>(manualPages)).putString("downloadPages",new JSONArray(waiting).toString())
            .putString("retryPages",new JSONArray(failed).toString())
            .putString("resolvingPage",resolving).apply();
    }
}
