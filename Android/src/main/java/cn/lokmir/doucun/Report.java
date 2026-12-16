package cn.lokmir.doucun;

import android.content.*;
import android.net.Uri;
import android.provider.DocumentsContract;
import org.json.*;
import java.io.*;
import java.util.concurrent.*;

final class Report {
    static final ExecutorService io=Executors.newSingleThreadExecutor();
    static String text(Store db){
        StringBuilder s=new StringBuilder("DouCun "+BuildConfig.VERSION_NAME+" · Android "+android.os.Build.VERSION.SDK_INT+"\n");
        JSONArray a=db.array("errors");
        for(int i=0;i<a.length();i++)s.append(a.optString(i)).append('\n');
        return s.toString();
    }
    static void export(Store db){
        String address=db.p.getString("tree","");
        if(address.isEmpty())return;
        io.execute(()->{
            if(!address.equals(db.p.getString("tree","")))return;
            try{
                ContentResolver cr=db.context.getContentResolver();
                Uri tree=Uri.parse(address);
                String uri=db.p.getString("reportFile","");
                Uri file;
                if(uri.isEmpty()){
                    Uri parent=DocumentsContract.buildDocumentUriUsingTree(tree,DocumentsContract.getTreeDocumentId(tree));
                    file=DocumentsContract.createDocument(cr,parent,"text/plain","DouCun-故障汇总.txt");
                    if(file==null)throw new IOException();
                    db.p.edit().putString("reportFile",file.toString()).apply();
                }else file=Uri.parse(uri);
                try(OutputStream out=cr.openOutputStream(file,"wt")){
                    out.write(text(db).getBytes("UTF-8"));
                }
                db.p.edit().putString("exportState","已更新").apply();
            }catch(Exception e){
                db.p.edit().putString("exportState","写入失败，请重新选择文件夹").apply();
            }
        });
    }
}
